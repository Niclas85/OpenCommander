import Foundation
import Darwin

private struct Failure: Error { let message: String }
@MainActor private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw Failure(message: message) }
}
@MainActor private func wait(_ predicate: () -> Bool) async throws {
    for _ in 0..<500 { if predicate() { return }; try await Task.sleep(nanoseconds: 10_000_000) }
    throw Failure(message: "timed out")
}
@MainActor private func request(_ name: String) -> CloudTransferQueue.Request {
    .init(kind: .upload, checkpoint: UUID(), bindings: [.init(endpoint: "fixture", account: "fixture-account")],
          source: "Fixture online:/Folder/" + name, destination: "Fixture online:/Target/" + name,
          remote: [.init(namespace: "fixture", components: [name], writing: true)], local: [])
}
@MainActor private final class Harness {
    var started: [UUID] = []
    var pending: [UUID: CheckedContinuation<CloudTransferQueue.Result, Error>] = [:]
    var reportProgress: (@MainActor (CloudTransferQueue.Progress) -> Void)?
    func run(_ request: CloudTransferQueue.Request, _ progress: @escaping @MainActor (CloudTransferQueue.Progress) -> Void) async throws -> CloudTransferQueue.Result {
        started.append(request.checkpoint)
        reportProgress = progress
        return try await withCheckedThrowingContinuation { pending[request.checkpoint] = $0 }
    }
    func stop(_ request: CloudTransferQueue.Request) { pending.removeValue(forKey: request.checkpoint)?.resume(throwing: CancellationError()) }
    func fail(_ request: CloudTransferQueue.Request, error: Error) {
        pending.removeValue(forKey: request.checkpoint)?.resume(throwing: error)
    }
    func complete(_ request: CloudTransferQueue.Request) {
        pending.removeValue(forKey: request.checkpoint)?.resume(returning: .init(operations: [
            .cloud(record: .init(action: "copy", source: request.source, destination: request.destination, actionKey: "copy"))]))
    }
}
@main private struct Main {
    @MainActor static func main() async {
        setbuf(stdout, nil)
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) { fputs("FAIL transfer-card test timeout\n", stderr); exit(1) }
        do { try await run() } catch { fputs("FAIL \(error)\n", stderr); exit(1) }
    }
    @MainActor static func run() async throws {
        var completedDownload = CloudTransferQueue.Job(id: UUID(), request: request("Timestamp.txt"), created: Date(), state: .completed)
        completedDownload.progress.timestampsNotPreserved = true
        let restoredDownload = try JSONDecoder().decode(CloudTransferQueue.Job.self, from: JSONEncoder().encode(completedDownload))
        try check(CommanderTransferCard(cloud: restoredDownload).completionNotice == L10n.get("transfer_timestamps_not_preserved"),
                  "Reopened cloud card lost the timestamp limitation")
        try check(CommanderTransferCard(cloud: completedDownload).progressPercentage == "100%",
                  "Verified cloud download must show completion")
        print("PASS completed cloud card restores the localized timestamp notice from persisted progress")
        let fm = FileManager.default, root = URL(fileURLWithPath: "/private/tmp/OpenCommander-TransferCards-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        print("TRANSFER_CARD_FIXTURE \(root.path)")
        var passed = 0
        func pass(_ text: String) { passed += 1; print("PASS " + text) }
        do {
            let language = L10n.currentLanguage
            defer { L10n.currentLanguage = language }
            L10n.currentLanguage = "de"
            var job = DurableTransferQueue.Job(source: "/source", destination: "/destination", state: .running)
            job.directoryCheck = .init(side: .destination, relativePath: "Ordner-日本語")
            try check(CommanderTransferCard(local: job).directoryCheckDescription(uptime: 100) == "Zielordner prüfen: Ordner-日本語",
                      "Held directory check lost its destination side or Unicode path")
            job.directoryCheckUptime = 100
            let waiting = CommanderTransferCard(local: job)
            try check(waiting.directoryCheckDescription(uptime: 99) == "Zielordner prüfen: Ordner-日本語" &&
                      waiting.directoryCheckDescription(uptime: 100.8) == "Zielordner prüfen: Ordner-日本語",
                      "New or invalid clock snapshot invented a wait")
            try check(waiting.directoryCheckDescription(uptime: 167) == "Zielordner prüfen: Ordner-日本語 · Wartezeit: 1 min 7 s",
                      "Running directory wait did not use the monotonic clock")
            job.requestedControl = "pause"
            try check(CommanderTransferCard(local: job).directoryCheckDescription(uptime: 168)?.hasSuffix("1 min 8 s") == true,
                      "Pending pause reset the still-running directory wait")
            job.directoryCheck = .init(side: .source, relativePath: "")
            job.directoryCheckUptime = 168
            try check(CommanderTransferCard(local: job).directoryCheckDescription(uptime: 170) == "Quellordner prüfen: / · Wartezeit: 2 s",
                      "Checking the source root was not labelled")
            job.state = .paused
            try check(CommanderTransferCard(local: job).directoryCheckDescription(uptime: 180) == nil,
                      "Paused card displayed a live directory check")
            pass("NAS card shows monotonic wait for the exact directory, retains pending Pause and clears when stopped")
        }
        do {
            let earlier = HistoryFailure(URLError(.timedOut))
            let newer = HistoryFailure(POSIXError(.ENOSPC))
            var online = CloudTransferQueue.Job(id: UUID(), request: request("Retry.txt"), created: Date(), state: .running)
            online.previousFailure = earlier
            let language = L10n.currentLanguage
            defer { L10n.currentLanguage = language }
            L10n.currentLanguage = "de"
            let german = CommanderTransferCard(cloud: online).errorMessage
            try check(german == earlier.message && german != nil, "retry card discarded the earlier failure")
            L10n.currentLanguage = "en"
            try check(CommanderTransferCard(cloud: online).errorMessage == earlier.message && earlier.message != german,
                      "earlier failure did not follow selected language")
            online.failure = newer; online.state = .failed
            try check(CommanderTransferCard(cloud: online).errorMessage == newer.message, "earlier failure hid the current one")
            online.archiveFailure(); online.state = .completed
            let completed = CommanderTransferCard(cloud: online)
            try check(completed.errorMessage == newer.message && completed.progressFraction == 1,
                      "completed card lost earlier failure or successful progress")
            pass("cloud retry and completion cards retain a localized earlier failure; current error takes precedence")
        }
        do {
            let language = L10n.currentLanguage
            defer { L10n.currentLanguage = language }
            let failure = HistoryFailure(NSError(domain: "OpenCommander.Cloud", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "cloud_undo_account"]))
            var job = CloudTransferQueue.Job(id: UUID(), request: request("Own account fixture.txt"), created: Date(), state: .failed)
            job.failure = failure
            let stored = try JSONEncoder().encode(job)
            let restored = try JSONDecoder().decode(CloudTransferQueue.Job.self, from: stored)
            L10n.currentLanguage = "de"
            let german = CommanderTransferCard(cloud: restored).errorMessage
            try check(german == L10n.get("cloud_transfer_original_connection") &&
                      german?.contains("ursprüngliches Cloud-Konto") == true &&
                      german?.contains("Rückgängig") == false,
                      "German transfer card incorrectly described Undo")
            job.archiveFailure()
            job.state = .completed
            L10n.currentLanguage = "en"
            let english = CommanderTransferCard(cloud: job).errorMessage
            try check(english == L10n.get("cloud_transfer_original_connection") &&
                      english?.contains("original cloud account") == true &&
                      english?.contains("Undo") == false &&
                      failure.undoMessage == L10n.get("cloud_undo_account"),
                      "Recovered transfer and Undo diagnostics did not retain their own context")
            pass("persisted cloud account mismatches use transfer guidance in both current and recovered cards")
        }
        do {
            let provider = root.appendingPathComponent("Library/CloudStorage/Fixture", isDirectory: true)
            try fm.createDirectory(at: provider, withIntermediateDirectories: true)
            let target = provider.appendingPathComponent("Output.txt")
            try check(SafeFileOperations.maySynchronizeExternally(target, home: root),
                      "provider target treated as a plain local folder")
            try check(!SafeFileOperations.maySynchronizeExternally(root.appendingPathComponent("Local.txt"), home: root),
                      "plain local volume incorrectly warned about synchronization")
            var local = DurableTransferQueue.Job(source: root.appendingPathComponent("Source.txt").path, destination: target.path)
            local.externalSynchronizationUnverified = true
            try check(CommanderTransferCard(local: local).completionNotice == nil, "notice appears before completion")
            local.state = .completed
            let saved = try JSONDecoder().decode(DurableTransferQueue.Job.self, from: JSONEncoder().encode(local))
            let language = L10n.currentLanguage
            defer { L10n.currentLanguage = language }
            L10n.currentLanguage = "de"
            try check(CommanderTransferCard(local: saved).completionNotice?.contains("Synchronisierung unbestätigt") == true,
                      "completed provider warning did not survive queue reload in German")
            L10n.currentLanguage = "en"
            try check(CommanderTransferCard(local: saved).completionNotice?.contains("External synchronization unconfirmed") == true,
                      "provider warning did not follow selected language")
            try check(CommanderTransferCard(local: saved).statusKey == "transfer_sync_unconfirmed",
                      "completed writeback card still claims generic completion in the heading")
            var queuedDownload = CloudTransferQueue.Job(id: UUID(), request: request("Synced.txt"), created: Date(), state: .completed)
            queuedDownload.progress.externalSynchronizationUnverified = true
            try check(CommanderTransferCard(cloud: queuedDownload).statusKey == "transfer_sync_unconfirmed",
                      "cloud download to a writeback mount lost the synchronization warning in the heading")
            queuedDownload.state = .running
            try check(CommanderTransferCard(cloud: queuedDownload).statusKey != "transfer_sync_unconfirmed",
                      "a running download cannot report file system completion")
            local.externalSynchronizationUnverified = nil
            try check(CommanderTransferCard(local: local).completionNotice == nil, "legacy local completion gained a provider warning")
            try check(CommanderTransferCard(local: local).statusKey == "transfer_completed", "ordinary local completion lost its status")
            pass("provider completion remains distinct from external synchronization after queue reload and language changes")
        }
        do {
            let target = root.appendingPathComponent("Unreachable/Output.txt", isDirectory: false)
            var job = DurableTransferQueue.Job(source: root.appendingPathComponent("Grösse %.txt").path,
                                               destination: target.path)
            try check(CommanderTransferCard(local: job).destinationToOpen == nil, "Unfinished job shows Open Destination")
            job.state = .completed
            let card = CommanderTransferCard(local: job)
            try check(card.destinationToOpen?.path == target.path && card.displayName == "Grösse %.txt",
                      "Rendering must keep the unavailable destination and preserve the displayed filename")
            job.destination = "Fixture online:/Output.txt"
            try check(CommanderTransferCard(local: job).destinationToOpen == nil, "Online path accepted as a local destination")
            job.destination = target.path; job.deleteToTrash = true
            try check(CommanderTransferCard(local: job).destinationToOpen == nil, "Deletion shows Open Destination")
            pass("completed path presentation preserves the destination without requiring filesystem access")
        }
        do {
            var preparing = DurableTransferQueue.Job(source: root.appendingPathComponent("PathSource").path,
                destination: root.appendingPathComponent("PathTarget").path)
            preparing.state = .queued; preparing.preparingPaths = true; preparing.bytes = 128; preparing.total = 1024
            try check(preparing.statusKey == "transfer_preparing_paths" && !preparing.isChecking && preparing.progressFraction == 0.125,
                "metadata preparation reports active copying/checksum progress")
            preparing.waitingForReservedPaths = true
            try check(preparing.statusKey == "transfer_waiting_paths", "known reservation blocker hidden behind metadata preparation")
            preparing.state = .paused; preparing.waitingForReservedPaths = false
            try check(preparing.statusKey == "transfer_paused", "late metadata presentation overrides explicit pause")
            preparing.state = .cancelled
            try check(preparing.statusKey == "transfer_cancelled_no_data", "late metadata presentation invents retained transfer bytes after pre-worker cancel")
            pass("background path preparation is distinct from copying/checksum work; blocker, pause and no-data cancel retain precedence")
        }
        do {
            var paused = DurableTransferQueue.Job(source: root.appendingPathComponent("Source").path,
                destination: root.appendingPathComponent("A/Source").path)
            paused.state = .paused
            var other = DurableTransferQueue.Job(source: root.appendingPathComponent("Other").path,
                destination: root.appendingPathComponent("C/Other").path)
            other.state = .paused
            var deletion = DurableTransferQueue.Job(source: paused.source, destination: paused.source, move: true)
            deletion.engine = "delete"; deletion.deleteToTrash = true; deletion.deletionProofPending = true
            var independent = DurableTransferQueue.Job(source: root.appendingPathComponent("Independent.txt").path,
                destination: root.appendingPathComponent("Independent.txt").path, move: true)
            independent.engine = "delete"; independent.deleteToTrash = true; independent.deletionProofPending = true
            let blocked = DurableTransferQueue.presentationSnapshot([paused, other, deletion, independent])
            try check(blocked[2].blockingTransferIDs == [paused.id.uuidString], "paused source reservation missing")
            try check(CommanderTransferCard(local: blocked[2]).statusKey == "transfer_waiting_paths", "reserved deletion falsely claims its full scan is running")
            try check(blocked[3].waitingForReservedPaths == false && blocked[3].statusKey == "transfer_delete_preparing", "independent deletion is blocked or hides its actual preparation")
            paused.state = .cancelled
            let released = DurableTransferQueue.presentationSnapshot([paused, other, deletion])
            try check(released[2].waitingForReservedPaths == false && released[2].statusKey == "transfer_delete_preparing", "released deletion never reaches actual preparation")
            try check(released[1].state == .paused, "releasing another reservation resumed an unrelated pause")
            var coordinated = released[2]; coordinated.waitingForReservedPaths = true
            try check(coordinated.statusKey == "transfer_waiting_paths", "coordinator reservation loses precedence over pending proof")
            pass("queued deletion names its paused/coordinated path blocker before preparation; independent deletion and released preparation remain distinct")
        }
        do {
            let id = UUID()
            var local = DurableTransferQueue.Job(source: root.appendingPathComponent("Local.txt").path, destination: root.appendingPathComponent("Output.txt").path)
            local.id = id
            let remote = CloudTransferQueue.Job(id: id, request: request("Grüße 日本語.txt"), created: local.created, state: .queued)
            let cards = CommanderTransferCard.merge(local: [local], cloud: [remote], uptime: 100)
            try check(cards.count == 2 && cards[0].id != cards[1].id, "same UUID conflated local/cloud control identity")
            try check(cards[0].identity == .local(id) && cards[1].identity == .cloud(id), "domain-qualified control route lost")
            var waiting = CloudTransferQueue.Job(id: UUID(), request: request("Wartend.txt"), created: Date(), state: .queued)
            waiting.blockingTransferIDs = [cards[1].id, cards[0].id]
            var failedCloud = remote
            failedCloud.state = .failed
            let owners = CommanderTransferCard.merge(local: [local], cloud: [failedCloud], uptime: 100)
            let short = String(id.uuidString.prefix(8))
            let blockers = CommanderTransferCard(cloud: waiting).pathBlockers(in: owners)
            try check(blockers?.names == "Grüße 日本語.txt [\(short)], Local.txt [\(short)]" &&
                      blockers?.awaitsIntervention == true, "blocked card confused cloud/local owner or lost the compact names")
            waiting.blockingTransferIDs = [cards[0].id]
            try check(CommanderTransferCard(cloud: waiting).pathBlockers(in: owners)?.awaitsIntervention == false,
                      "unrelated failure suggested action on a queued blocker")
            waiting.state = .running
            try check(CommanderTransferCard(cloud: waiting).pathBlockers(in: owners) == nil, "running card still showed a path blocker")
            pass("waiting cards preserve Linux-style blocker names and short IDs with domain-correct intervention")
            try check(cards[0].id == id.uuidString && cards[1].id == "cloud-" + id.uuidString, "local accessibility identity changed or cloud not qualified")
            try check(cards[1].displayName == "Grüße 日本語.txt" && cards[1].routeDescription.contains("Fixture online:/"), "online route was treated as a local filesystem path")
            pass("same original UUID in local/cloud stays two independent control/accessibility identities; literal Unicode cloud label preserved")
        }
        do {
            var cloud = CloudTransferQueue.Job(id: UUID(), request: request("Unknown.txt"), created: Date(timeIntervalSince1970: 1000), state: .running)
            cloud.elapsed = 3; cloud.progress.bytes = 17; cloud.progress.phase = .reading
            let card = CommanderTransferCard(cloud: cloud, uptime: 100)
            try check(card.indeterminate && !card.hasKnownTotal && card.rateObservation == nil, "unknown cloud total invented a percentage/rate baseline")
            try check(card.activeElapsed(uptime: 110) == 13, "cloud duration did not follow uptime")
            cloud.state = .paused
            let paused = CommanderTransferCard(cloud: cloud, uptime: 100)
            try check(!paused.indeterminate && paused.progressPercentage == nil && paused.activeElapsed(uptime: 10000) == 3,
                      "paused duration kept running or its unknown size became 0 percent")
            cloud.state = .running; cloud.progress.total = 17; cloud.progress.phase = .verifying
            let verifying = CommanderTransferCard(cloud: cloud, uptime: 100)
            try check(verifying.progressFraction < 1 && verifying.statusKey == "transfer_phase_verifying_data", "unverified copy advertised completed percentage")
            cloud.state = .completed
            let unacknowledged = CommanderTransferCard(cloud: cloud)
            try check(unacknowledged.progressFraction == 1 && !unacknowledged.canForget, "completed cloud card removable before History acknowledgement")
            cloud.historyCommitted = true
            try check(CommanderTransferCard(cloud: cloud).canForget, "acknowledged completed cloud card cannot be removed")
            pass("unknown totals stay indeterminate; active cloud time is monotonic and pause-aware;100% and card-removal ownership remain separate")
        }
        do {
            var local = DurableTransferQueue.Job(source: "/fixture/source", destination: "/fixture/target")
            local.state = .running; local.workPhase = .planning
            local.elapsed = 7; local.activeWorkerUptime = 100
            local.activeSince = Date(timeIntervalSince1970: 1)
            let planning = CommanderTransferCard(local: local)
            try check(planning.activeElapsed(uptime: 99) == 7 && planning.activeElapsed(uptime: 112) == 19,
                      "local duration followed a wall-clock timestamp or went backwards")
            var paused = local; paused.state = .paused
            try check(CommanderTransferCard(local: paused).activeElapsed(uptime: 1000) == 7,
                      "local paused card kept counting time")
            try check(planning.indeterminate && !planning.hasKnownTotal && planning.progressDescription == "—",
                      "planning claims a known zero-byte transfer")
            local.workPhase = .copying; local.filesDone = 2; local.filesTotal = 4
            let emptyFiles = CommanderTransferCard(local: local)
            try check(!emptyFiles.indeterminate && emptyFiles.hasKnownTotal && emptyFiles.progressDescription == "50%",
                      "a tree of empty files lost its count progress")
            local.workPhase = .verifying; local.bytes = 42; local.total = 42
            local.checkedBytes = 42; local.checkingTotal = 42
            let checked = CommanderTransferCard(local: local)
            try check(checked.isChecking && checked.checkingFraction == 1 && checked.progressDescription == "99%",
                      "completed checksum made an uncommitted job appear complete")
            local.workPhase = .publishing
            try check(CommanderTransferCard(local: local).indeterminate && CommanderTransferCard(local: local).progressDescription == "—",
                      "publishing claims a known percent or hides active work")
            local.state = .completed
            try check(!CommanderTransferCard(local: local).indeterminate && CommanderTransferCard(local: local).progressDescription == "100%",
                      "published local job did not reach 100 percent")

            var cloud = CloudTransferQueue.Job(id: UUID(), request: request("Files"), created: Date(), state: .running)
            cloud.progress = .init(phase: .reading, bytes: 10, files: 2, fileTotal: 4)
            let count = CommanderTransferCard(cloud: cloud)
            try check(!count.indeterminate && !count.hasKnownTotal && count.progressDescription == "50%" && count.rateObservation == nil,
                      "cloud count progress invented a known byte total or ETA")
            cloud.progress.files = 4
            try check(CommanderTransferCard(cloud: cloud).progressDescription == "99%", "all file counts falsely completed cloud publication")
            cloud.progress.phase = .publishing
            try check(CommanderTransferCard(cloud: cloud).indeterminate, "cloud publishing reported measurable progress")
            cloud.state = .completed
            try check(CommanderTransferCard(cloud: cloud).progressDescription == "100%", "completed cloud count did not reach 100 percent")
            pass("planning and publication stay indeterminate; file counts provide fallback; verified bytes reserve 100 percent for completed jobs")
        }
        do {
            var cloud = CloudTransferQueue.Job(id: UUID(), request: request("D1"), created: Date(), state: .running)
            cloud.progress = .init(phase: .uploading, bytes: 1_048_861, total: 1_049_411, files: 14, fileTotal: 37)
            try check(CommanderTransferCard(cloud: cloud).progressPercentage == "37%",
                      "Uploading and verification would jump between different scales")
            cloud.progress.phase = .verifying
            try check(CommanderTransferCard(cloud: cloud).progressPercentage == "37%",
                      "OneDrive verification appeared nearly done while 23 files remained")
            cloud.progress.bytes = 1_049_411
            cloud.progress.files = 37
            try check(CommanderTransferCard(cloud: cloud).progressPercentage == "99%",
                      "Tree verification reached 100 percent before verified publication")
            cloud.state = .completed
            try check(CommanderTransferCard(cloud: cloud).progressPercentage == "100%",
                      "Completed cloud tree did not reach 100 percent")
            pass("cloud folder verification shows remaining file work after most bytes are copied")
        }
        do {
            var cloud = CloudTransferQueue.Job(id: UUID(), request: request("Destination"), created: Date(), state: .running)
            let older = try JSONDecoder().decode(CloudTransferQueue.Progress.self,
                from: Data("{\"phase\":\"publishing\",\"bytes\":100,\"total\":400}".utf8))
            cloud.progress = older
            try check(older.valid && older.destinationWork == nil && CommanderTransferCard(cloud: cloud).indeterminate,
                "Previously saved progress no longer decodes with the same presentation")
            cloud.progress.destinationWork = .init(phase: .writing)
            let writing = CommanderTransferCard(cloud: cloud)
            try check(!writing.indeterminate && !writing.isChecking && writing.progressPercentage == "25%" &&
                writing.statusKey == "transfer_running" && writing.writingCloudDestination,
                "Writing the destination appeared as an indeterminate publication")

            var rate = TransferRateEstimator()
            cloud.progress.destinationWork = nil
            cloud.progress.phase = .reading
            cloud.progress.bytes = 50
            let provider = CommanderTransferCard(cloud: cloud)
            _ = rate.observe(provider.rateObservation!, uptime: 100, writingCloudDestination: provider.writingCloudDestination)
            try check(rate.observe(writing.rateObservation!, uptime: 101,
                writingCloudDestination: writing.writingCloudDestination) == nil,
                "The writing speed estimate included the preceding download")
            cloud.progress.phase = .publishing
            cloud.progress.bytes = 200
            cloud.progress.destinationWork = .init(phase: .writing)
            let writingLater = CommanderTransferCard(cloud: cloud)
            let localRate = rate.observe(writingLater.rateObservation!, uptime: 102,
                writingCloudDestination: writingLater.writingCloudDestination)
            try check(localRate?.bytesPerSecond == 100, "Local writing did not build an independent speed sample")

            cloud.progress.phase = .verifying
            cloud.progress.destinationWork = .init(phase: .checkingPartial, checked: 8, total: 16)
            let checking = CommanderTransferCard(cloud: cloud)
            try check(checking.isChecking && checking.showsOverallProgress && checking.progressFraction == 0.5 &&
                checking.checkingFraction == 0.5 && checking.statusKey == "transfer_phase_checking_data",
                "Checking a saved local prefix did not display a separate verification counter")

            cloud.progress.bytes = 400
            cloud.progress.destinationWork = .init(phase: .verifying, checked: 2, total: 8, countsEntries: true)
            let verifying = CommanderTransferCard(cloud: cloud)
            try check(verifying.isChecking && verifying.checkingQuantityDescription == "2 / 8" &&
                verifying.checkingFraction == 0.25 && verifying.progressPercentage == "99%",
                "Checking destination entries changed the overall fraction or the unit")
            cloud.progress.destinationWork = .init(phase: .verifying, checked: 9, total: 8)
            try check(!cloud.progress.valid, "Invalid destination verification counters were accepted")

            cloud.progress.destinationWork = .init(phase: .publishing)
            cloud.progress.phase = .publishing
            let publishing = CommanderTransferCard(cloud: cloud)
            try check(publishing.indeterminate && !publishing.isChecking && publishing.statusKey == "transfer_phase_publishing",
                "The final local publication reused stale verification details")
            cloud.progress.destinationWork = nil
            cloud.state = .completed
            try check(CommanderTransferCard(cloud: cloud).progressPercentage == "100%", "The completed destination did not reach 100 percent")
            pass("cloud destination writing, prefix and metadata verification, publishing and completion have distinct progress and speed")
        }
        do {
            var cloud = CloudTransferQueue.Job(id: UUID(), request: request("Gallery"), created: Date(), state: .running)
            cloud.progress = .init(phase: .uploading, bytes: 18_000, total: 32_000, files: 16, fileTotal: 30)
            var cloudMeter = TransferRateEstimator()
            let cloudStart = CommanderTransferCard(cloud: cloud).rateObservation!
            try check(cloudMeter.observe(cloudStart, uptime: 100) == nil, "one sample predicted cloud tree duration")
            cloud.progress.bytes = 20_000; cloud.progress.files = 18
            let cloudCopy = CommanderTransferCard(cloud: cloud).rateObservation!
            let estimate = cloudMeter.observe(cloudCopy, uptime: 101)
            try check(estimate?.bytesPerSecond == 2_000 && estimate?.remaining == 6,
                "agreement between byte and file rates did not produce a cloud tree ETA")
            cloud.progress.phase = .verifying
            try check(cloudMeter.observe(CommanderTransferCard(cloud: cloud).rateObservation!, uptime: 102) == nil,
                      "cloud verification reused copying ETA")

            var nas = DurableTransferQueue.Job(source: "/source/Mixed", destination: "/target/Mixed")
            nas.engine = "nas-exclusive"; nas.state = .running; nas.workPhase = .copying
            nas.filesDone = 2; nas.filesTotal = 8; nas.bytes = 2_000_000; nas.total = 8_000_000
            var nasMeter = TransferRateEstimator()
            _ = nasMeter.observe(CommanderTransferCard(local: nas).rateObservation!, uptime: 100)
            nas.filesDone = 4; nas.bytes = 4_000_000
            try check(nasMeter.observe(CommanderTransferCard(local: nas).rateObservation!, uptime: 101)?.remaining == 2,
                      "agreement between byte and file rates did not produce a NAS tree ETA")
            nas.workPhase = .verifying; nas.bytes = 4_500_000
            let interleaved = nasMeter.observe(CommanderTransferCard(local: nas).rateObservation!, uptime: 102)
            try check(interleaved?.bytesPerSecond == 1_250_000 && interleaved?.remaining == nil,
                      "NAS verification lost copy-rate history or continued to predict duration")

            var mixed = TransferRateEstimator()
            nas.workPhase = .copying; nas.filesTotal = 20_004; nas.total = 7_522_886_128
            nas.filesDone = 10_000; nas.bytes = 10_000
            _ = mixed.observe(CommanderTransferCard(local: nas).rateObservation!, uptime: 100)
            nas.filesDone = 10_100; nas.bytes += 100
            let uneven = mixed.observe(CommanderTransferCard(local: nas).rateObservation!, uptime: 101)
            try check(uneven?.bytesPerSecond == 100 && uneven?.remaining == nil,
                      "a short run of small files predicted the remaining mixed NAS workload")
            try check(mixed.observe(CommanderTransferCard(local: nas).rateObservation!, uptime: 104) == nil,
                      "stalled NAS work retained speed or ETA")
            pass("tree ETA appears only when byte and file projections agree during cloud or NAS copying")
        }
        do {
            let harness = Harness()
            var uptime: TimeInterval = 100
            let queue = try CloudTransferQueue(directory: root.appendingPathComponent("RateAfterResume"),
                uptime: { uptime }, validateBindings: { _ in }, execute: harness.run)
            let transfer = request("RateAfterResume.txt")
            let id = try queue.enqueue(transfer)
            try await wait { harness.started.count == 1 }
            func report(_ bytes: Int64) {
                harness.reportProgress?(.init(phase: .uploading, bytes: bytes, total: 10_000))
            }
            func sample(_ estimator: inout TransferRateEstimator) throws -> TransferRateEstimator.Estimate? {
                guard let snapshot = queue.snapshot().first(where: { $0.id == id }),
                      let observation = CommanderTransferCard(cloud: snapshot, uptime: uptime).rateObservation else {
                    throw Failure(message: "running transfer has no rate observation")
                }
                return estimator.observe(observation, uptime: uptime)
            }
            var estimator = TransferRateEstimator()
            report(2_000)
            try check(sample(&estimator) == nil, "first worker invented a rate")
            uptime = 101
            report(3_000)
            try check(sample(&estimator)?.bytesPerSecond == 1_000, "first worker rate missing")
            try queue.control(id, .pause)
            harness.stop(transfer)
            try await wait { queue.snapshot().first?.state == .paused }
            uptime = 102
            try queue.resume(id)
            try await wait { harness.started.count == 2 }
            report(4_000)
            try check(sample(&estimator) == nil, "offscreen pause/resume used samples from the old worker")
            uptime = 103
            report(6_000)
            let fresh = try sample(&estimator)
            try check(fresh?.bytesPerSecond == 2_000 && fresh?.remaining == 2, "resumed worker did not compute a fresh ETA")
            uptime = 106
            try check(sample(&estimator) == nil, "stalled resumed worker retained a fixed ETA")
            harness.complete(transfer)
            try await wait { queue.snapshot().first?.state == .completed }
            pass("offscreen pause/resume discards old rate samples, recalculates ETA from new bytes and clears it on stall")
        }
        do {
            var cloud = CloudTransferQueue.Job(id: UUID(), request: request("CloudPhases"), created: Date(), state: .running)
            try check(CommanderTransferCard(cloud: cloud).statusKey == "transfer_preparing_paths",
                "Preparing cloud transfer already claims to be copying")
            cloud.progress = .init(phase: .uploading, bytes: 1, total: nil)
            try check(CommanderTransferCard(cloud: cloud).statusKey == "remote_upload_phase",
                "Cloud upload hides the actual transfer phase")
            pass("running cloud cards distinguish path checks from uploads")
        }
        do {
            var cloud = CloudTransferQueue.Job(id: UUID(), request: request("RetainedSource"), created: Date(), state: .failed)
            cloud.cancellationRecoveryRequired = true
            try check(!CommanderTransferCard(cloud: cloud).canCancel && !CommanderTransferCard(cloud: cloud).canForget && cloud.holdsReservation,
                "Unresolved source retirement exposed Cancel/Remove or lost its path reservation")
            cloud.coldCancellationRecovery = true; cloud.cancellationRecoveryRequired = nil
            try check(!CommanderTransferCard(cloud: cloud).canForget && cloud.holdsReservation,
                "Saved Cancel marker alone did not preserve recovery ownership")
            cloud.cancellationRecoveryRequired = true
            try check(CommanderTransferCard(cloud: cloud).statusKey == "transfer_cancel_recovery", "Persisted pending Cancel was presented as an ordinary paused transfer")
            cloud.coldCancellationRecovery = nil
            cloud.state = .running
            try check(CommanderTransferCard(cloud: cloud).canCancel, "An active explicit recovery retry cannot be stopped")
            cloud.state = .cancelled
            try check(!CommanderTransferCard(cloud: cloud).canForget, "Damaged cancelled state discarded unresolved recovery")
            cloud.cancellationRecoveryRequired = nil
            try check(CommanderTransferCard(cloud: cloud).canForget, "Ordinary verified cancellation lost card removal")
            pass("unresolved source retirement keeps recovery ownership and disables idle Cancel/Remove; active retry and ordinary cancellation retain their controls")
        }
        do {
            var cloud = CloudTransferQueue.Job(id: UUID(), request: request("DetachedCloudTarget"), created: Date(), state: .paused)
            cloud.failure = HistoryFailure(NSError(domain: "OpenCommander.Cloud", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "transfer_nas_reconnect"]))
            let card = CommanderTransferCard(cloud: cloud)
            try check(card.compact && card.needsReconnect && card.errorMessage == L10n.get("transfer_nas_reconnect"),
                "Compact cloud card hid the target reconnection message")
            cloud.coldCancellationRecovery = true
            let cancellation = CommanderTransferCard(cloud: cloud)
            try check(cancellation.statusKey == "transfer_cancel_recovery" && cancellation.needsReconnect,
                "Cloud card hid the pending Cancel or detached target reason")
            pass("paused cloud card retains reconnect guidance in compact mode, including pending Cancel")
        }
        do {
            var local: [DurableTransferQueue.Job] = [], cloud: [CloudTransferQueue.Job] = []
            for index in 0..<120 {
                var job = DurableTransferQueue.Job(source: "/synthetic/local/\(index)", destination: "/synthetic/output/\(index)")
                job.created = Date(timeIntervalSince1970: Double(index)); job.state = index == 0 ? .paused : .completed
                local.append(job)
                cloud.append(.init(id: job.id, request: request("Cloud-\(index)"), created: job.created.addingTimeInterval(0.5), state: index == 0 ? .queued : .completed))
            }
            let merged = CommanderTransferCard.merge(local: local, cloud: cloud)
            let ids = (0..<5).flatMap { CommanderTransferCard.page(merged, index: $0).jobs.map(\.id) }
            try check(ids.count == 240 && Set(ids).count == 240, "mixed pages duplicated/dropped cards with cross-domain UUID collisions")
            try check(CommanderTransferCard.page(merged, index: 100).index == 4 && CommanderTransferCard.page(merged, index: -10).index == 0, "mixed page bounds not clamped")
            let remaining = merged.filter { $0.state != .completed }
            let after = CommanderTransferCard.page(remaining, index: 4)
            try check(after.index == 0 && after.count == 1 && after.jobs.count == 2, "removing completed mixed cards left an empty stale page")
            pass("240 interleaved local/cloud cards cover all pages once; removing completions clamps the last page immediately without losing paused/queued cards")
        }
        do {
            let h = Harness(), a = request("A"), b = request("B"), c = request("C"), d = request("D")
            let path = root.appendingPathComponent("queue")
            var q: CloudTransferQueue? = try .init(directory: path, limit: 2, validateBindings: { _ in }, execute: h.run)
            let aID = try q!.enqueue(a), bID = try q!.enqueue(b), cID = try q!.enqueue(c), dID = try q!.enqueue(d)
            try await wait { h.started.count == 2 }
            try q!.pauseAll()
            try check(q!.snapshot().filter { $0.state == .paused }.count == 2 && h.started.count == 2, "pause-all started queued work between individual controls")
            h.stop(a); h.stop(b)
            try await wait { q!.snapshot().allSatisfy { $0.state == .paused } }
            try q!.resumeAll(); try await wait { h.started.count == 4 }
            try q!.control(dID, .cancel)
            h.complete(a)
            try await wait { q!.snapshot().first { $0.id == aID }?.state == .completed && h.started.contains(c.checkpoint) }
            try q!.control(bID, .pause); h.stop(b)
            try q!.control(cID, .pause); h.stop(c)
            try await wait { q!.snapshot().first { $0.id == bID }?.state == .paused && q!.snapshot().first { $0.id == cID }?.state == .paused }
            try q!.toggleCompact(cID)
            try q!.forgetCompleted()
            try check(q!.snapshot().count == 4 && q!.snapshot().first { $0.id == aID }?.canForget == false, "unacknowledged completion disappeared")
            let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
            _ = try history.acceptCloud(id: aID, operations: q!.result(aID)!.operations)
            try q!.acknowledgeHistory(aID); try q!.forgetCompleted()
            let expected = Set([bID, cID, dID])
            try check(Set(q!.snapshot().map(\.id)) == expected, "bulk completion cleanup removed paused/cancelled cards")
            try check(fm.fileExists(atPath: path.appendingPathComponent(aID.uuidString + ".receipt.json").path), "card removal deleted receipt")
            q = nil; await Task.yield()
            let reopened = try CloudTransferQueue(directory: path, validateBindings: { _ in }, execute: h.run)
            try check(Set(reopened.snapshot().map(\.id)) == expected && reopened.snapshot().first { $0.id == cID }?.compact == false,
                      "reopen lost mixed state/card detail preference")
            try check(try history.snapshot().history.count == 1, "card removal lost actual durable History")
            pass("actual cloud pause/resume-all is atomic; completed-card removal waits for fsynced History, preserves other states/receipts and card detail preference across reopen")
        }
        do {
            let h = Harness(), failed = request("Failed.txt"), paused = request("Paused.txt"), cancelled = request("Cancelled.txt")
            let directory = root.appendingPathComponent("bulk-retry")
            var first: CloudTransferQueue? = try .init(directory: directory, limit: 2, validateBindings: { _ in }, execute: h.run)
            let failedID = try first!.enqueue(failed), pausedID = try first!.enqueue(paused), cancelledID = try first!.enqueue(cancelled)
            try await wait { h.started.count == 2 }
            try first!.control(cancelledID, .cancel)
            try first!.control(pausedID, .pause)
            h.stop(paused)
            h.fail(failed, error: URLError(.notConnectedToInternet))
            try await wait { first!.snapshot().map(\.state) == [.failed, .paused, .cancelled] }
            let earlierFailure = first!.snapshot()[0].failure
            first = nil; await Task.yield()
            let reopened = try CloudTransferQueue(directory: directory, validateBindings: { _ in }, execute: h.run)
            try check(reopened.snapshot().map(\.state) == [.failed, .paused, .cancelled] && h.started.count == 2,
                      "cold load retried stopped jobs without an explicit command")
            try reopened.resumeAll()
            try await wait { h.started.count == 4 }
            let retried = reopened.snapshot()
            try check(retried.map(\.id) == [failedID, pausedID, cancelledID] &&
                      retried.map(\.state) == [.running, .running, .cancelled] &&
                      earlierFailure != nil && retried[0].previousFailure?.message == earlierFailure?.message &&
                      !h.started.contains(cancelled.checkpoint), "bulk retry lost failure evidence or repeated Cancel")
            h.complete(failed); h.complete(paused)
            try await wait { reopened.snapshot().map(\.state) == [.completed, .completed, .cancelled] }
            try check(try reopened.result(failedID)?.operations.count == 1 &&
                      reopened.result(pausedID)?.operations.count == 1 && reopened.result(cancelledID) == nil,
                      "bulk retry did not retain one receipt for each original transfer")
            pass("cold Resume all retries failed and paused cloud IDs, retains previous failure, and keeps the cancelled request dormant")
        }
        do {
            var local = DurableTransferQueue.Job(source: "/synthetic/NAS-tree", destination: "/synthetic/NAS-output")
            local.engine = "nas-exclusive"; local.state = .running
            local.bytes = 512; local.total = 4096
            local.workPhase = .checkingPartial; local.checkedBytes = 1024; local.checkingTotal = 1024
            let card = CommanderTransferCard(local: local)
            try check(card.isChecking && card.showsOverallProgress && card.checkingFraction == 1 && card.progressFraction == 0.125,
                "A verified NAS leaf/prefix invented100% for the whole transaction")
            pass("NAS prefix/leaf checking keeps overall copied fraction separate from checked-byte progress")
            local.workPhase = .verifying; local.checkingEntries = true
            local.checkedBytes = 3; local.checkingTotal = 12
            let metadata = CommanderTransferCard(local: local)
            try check(metadata.isChecking && metadata.checkingFraction == 0.25 &&
                      metadata.checkingQuantityDescription == "3 / 12",
                      "NAS metadata verification displayed an entry count as a byte size")
            pass("NAS metadata detail displays entry counts independently of the copy byte counter")
            local.checkingReceipt = true; local.bytes = local.total
            let receipt = CommanderTransferCard(local: local)
            try check(receipt.isChecking && receipt.statusKey == "transfer_phase_verifying_receipt" &&
                      receipt.checkingQuantityDescription == "3 / 12" && receipt.progressFraction < 1,
                      "NAS final receipt verification lost its label, count, or running state")
            pass("NAS Undo receipt verification displays its own phase and reserves 100% for completion")
        }
        do {
            let destination = "/TestTransfers/Folder"
            var job = DurableTransferQueue.Job(source: "/Source/Folder", destination: destination, state: .paused)
            job.engine = "nas-exclusive"
            job.nasCancelPending = true
            job.failure = HistoryFailure(NASExclusiveCopy.Failure.changedTarget)
            job.targetReadbackFailurePath = "Nested/Proof.bin"
            let saved = try JSONDecoder().decode(DurableTransferQueue.Job.self, from: JSONEncoder().encode(job))
            let path = destination + "/Nested/Proof.bin"
            try check(saved.failedTargetReadbackPath == path &&
                      saved.errorMessage == L10n.get("transfer_target_readback_failed") + "\n" + path,
                      "Pending NAS cleanup lost its localized verification error or exact path")
            job.nasCancelPending = false
            try check(job.failedTargetReadbackPath == nil, "Ordinary pause showed a stale failed path")
            job.nasCancelPending = true
            job.errorKey = "transfer_nas_reconnect"
            try check(job.failedTargetReadbackPath == nil, "Reconnect showed a stale failed path")
            pass("interrupted NAS cancellation displays only a current verified destination failure")
        }
        do {
            let destination = "/TestDownloads/Cloud Bundle"
            let request = CloudTransferQueue.Request(kind: .download, checkpoint: UUID(),
                bindings: [.init(endpoint: "fixture", account: "fixture-account")],
                source: "Fixture online:/Cloud Bundle", destination: destination,
                remote: [.init(namespace: "fixture", components: ["Cloud Bundle"], writing: false)], local: [])
            var job = CloudTransferQueue.Job(id: UUID(), request: request, created: Date(), state: .failed)
            job.failure = HistoryFailure(NASExclusiveCopy.Failure.changedTarget)
            job.targetReadbackFailurePath = "Nested/Grüße.bin"
            let saved = try JSONDecoder().decode(CloudTransferQueue.Job.self, from: JSONEncoder().encode(job))
            let card = CommanderTransferCard(cloud: saved)
            let failedPath = destination + "/Nested/Grüße.bin"
            try check(card.failedTargetReadbackPath == failedPath &&
                card.errorMessage == L10n.get("transfer_target_readback_failed") + "\n" + failedPath && !card.canForget,
                "Cloud destination conflict lost its localized explanation, path or recovery card")
            job.targetReadbackFailurePath = "../Separate.txt"
            try check(CommanderTransferCard(cloud: job).failedTargetReadbackPath == nil,
                "A persisted relative name escaped its destination in the error detail")
            job.targetReadbackFailurePath = ""
            try check(CommanderTransferCard(cloud: job).failedTargetReadbackPath == destination,
                "The failed destination of a single-file download was lost")
            job.archiveFailure()
            job.state = .running
            try check(CommanderTransferCard(cloud: job).failedTargetReadbackPath == nil && job.previousFailure != nil,
                "Retry kept a stale destination conflict or lost the previous error")
            pass("cloud readback conflict survives cold serialization, renders the exact safe path and archives the previous reason on retry")
        }
        print("PASS TRANSFER_CARD_TOTAL \(passed); owned fixture, controlled cloud executor, no network/accounts/personal files")
    }
}
