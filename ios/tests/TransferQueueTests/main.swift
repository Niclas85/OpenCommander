import Foundation
import Darwin
setbuf(stdout, nil)

func require(_ value: @autoclosure () -> Bool, _ message: String) { if !value() { fatalError(message) } }
func waitFor(_ condition: () -> Bool, timeout: TimeInterval = 30) {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    require(condition(), "queue condition timed out")
}

func savePausedCopy(from source: URL, to target: URL, in directory: URL) throws -> UUID {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    // A copy paused before it ever ran intentionally owns no recovery reservation.
    let job = DurableTransferQueue.Job(source: source.path, destination: target.path,
                                       state: .paused, mayHaveStarted: true)
    let jobs = try JSONSerialization.jsonObject(with: JSONEncoder().encode([job]))
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 2, "jobs": jobs])
        .write(to: directory.appendingPathComponent("copy-jobs-v1.json"))
    return job.id
}
do {
    let language = L10n.currentLanguage
    defer { L10n.currentLanguage = language }
    var coded = DurableTransferQueue.Job(source: "/synthetic/source", destination: "/synthetic/target")
    coded.failure = HistoryFailure(POSIXError(.ENOSPC))
    let data = try JSONEncoder().encode(coded)
    let reopened = try JSONDecoder().decode(DurableTransferQueue.Job.self, from: data)
    L10n.currentLanguage = "de"
    require(reopened.errorMessage == L10n.get("history_error_space") && reopened.errorMessage!.contains("Speicher"), "saved ENOSPC not German")
    let volumeFailure = try JSONDecoder().decode(HistoryFailure.self,
        from: JSONEncoder().encode(HistoryFailure(DurableFileCopy.Failure.targetVolumeChanged)))
    require(volumeFailure.code == 6 && volumeFailure.message.contains("anderes Laufwerk"),
            "Changed target volume did not retain a distinct localized diagnosis")
    require(HistoryFailure(POSIXError(.ENOENT)).message == L10n.get("history_error_missing"),
            "Missing target did not retain the existing unavailable-path diagnosis")
    L10n.currentLanguage = "en"
    require(volumeFailure.message.contains("different volume"), "Changed target volume diagnostic did not follow selected language")
    require(reopened.errorMessage == L10n.get("history_error_space") && reopened.errorMessage!.contains("free space"), "saved ENOSPC not dynamically translated")
    require(!String(decoding: data, as: UTF8.self).contains("free space"), "queue persisted translated OS error")
    let iCloudError = NSError(domain: NSCocoaErrorDomain, code: NSUbiquitousFileUbiquityServerNotAvailable,
                             userInfo: [NSLocalizedDescriptionKey: "Private system diagnostic"])
    coded.failure = HistoryFailure(iCloudError)
    let cloudBytes = try JSONEncoder().encode(coded)
    let cloudJob = try JSONDecoder().decode(DurableTransferQueue.Job.self, from: cloudBytes)
    for language in ["de", "en"] {
        L10n.currentLanguage = language
        require(cloudJob.errorMessage == L10n.get("cloud_temporarily_unavailable") &&
                HistoryFailure.presentation(iCloudError) == L10n.get("cloud_temporarily_unavailable"),
                "iCloud connection errors must use the translated temporary-unavailability message")
    }
    require(!String(decoding: cloudBytes, as: UTF8.self).contains("Private system diagnostic"),
            "The transfer queue preserved a raw iCloud diagnostic")
    coded.failure = reopened.failure
    print("PASS iCloud provider connection error remains specific and localized after queue reopen")
    var completedRetry = reopened
    completedRetry.state = .completed
    require(completedRetry.errorMessage == nil, "successful retry still displays stale failure")
    let completedBytes = try JSONEncoder().encode(completedRetry)
    let completedReopened = try JSONDecoder().decode(DurableTransferQueue.Job.self, from: completedBytes)
    require(completedReopened.errorMessage == nil && completedReopened.failure != nil,
            "successful retry must hide old error while preserving prior-attempt evidence")
    completedRetry.state = .failed
    require(completedRetry.errorMessage != nil, "current failure was hidden")
    print("PASS completed retry hides stale error, preserves persisted failure evidence and still shows current failures")
    var cancelled = DurableTransferQueue.Job(source: "/synthetic/source", destination: "/synthetic/target")
    cancelled.state = .cancelled
    require(cancelled.statusKey == "transfer_cancelled_no_data", "queued cancellation falsely claims retained partial data")
    for property in ["staging", "recovery", "backup", "quarantine"] {
        var retained = cancelled
        if property == "staging" { retained.staging = "/synthetic/stage" }
        if property == "recovery" { retained.recoveryPath = "/synthetic/recovery" }
        if property == "backup" { retained.backup = "/synthetic/backup" }
        if property == "quarantine" { retained.quarantine = "/synthetic/quarantine" }
        let restored = try JSONDecoder().decode(DurableTransferQueue.Job.self, from: JSONEncoder().encode(retained))
        require(restored.statusKey == "transfer_cancelled", "retained cancellation data hidden after reopen: " + property)
    }
    L10n.currentLanguage = "de"
    require(L10n.get(cancelled.statusKey).contains("keine"), "cancelled-without-data German caption missing")
    L10n.currentLanguage = "en"
    require(L10n.get(cancelled.statusKey).contains("no partial"), "cancelled-without-data English caption missing")
    print("PASS queued cancellation has no false retention claim; staged/recovery/backup/quarantine data stay explicit after reopen")
    var legacy = DurableTransferQueue.Job(source: "/synthetic/source", destination: "/synthetic/target")
    legacy.state = .failed; legacy.error = "PRIVATE_LEGACY_HOST_ENGLISH"
    let legacyBytes = try JSONEncoder().encode(legacy)
    let legacyReopened = try JSONDecoder().decode(DurableTransferQueue.Job.self, from: legacyBytes)
    require(legacyReopened.error == legacy.error && legacyReopened.errorMessage == L10n.get("history_error_legacy"),
            "legacy diagnostic was discarded or displayed without selected-language presentation")
    legacy.error = nil
    legacy.errorKey = "PRIVATE_UNRECOGNIZED_TRANSFER_ERROR_KEY"
    let legacyKeyReopened = try JSONDecoder().decode(DurableTransferQueue.Job.self, from: JSONEncoder().encode(legacy))
    require(legacyKeyReopened.errorKey == legacy.errorKey && legacyKeyReopened.errorMessage == L10n.get("history_error_legacy"),
            "an unrecognized historical error key must render a generic localized message")
    legacy.failure = HistoryFailure(POSIXError(.ENOSPC))
    require(legacy.errorMessage == legacy.failure?.message, "an unrecognized error key must not hide a known coded failure")
    print("PASS legacy raw diagnostic remains preserved, but presentation uses a localized explanation rather than host/private text")
    var deletion = DurableTransferQueue.Job(source: "/synthetic/source", destination: "/synthetic/source", state: .failed)
    deletion.deleteToTrash = false
    deletion.errorKey = "transfer_delete_changed"
    deletion.failure = HistoryFailure(POSIXError(.EROFS))
    let restoredDeletion = try JSONDecoder().decode(DurableTransferQueue.Job.self, from: JSONEncoder().encode(deletion))
    for language in ["de", "en"] {
        L10n.currentLanguage = language
        require(restoredDeletion.errorKey == "transfer_delete_changed" &&
                restoredDeletion.failure?.code == Int(EROFS) &&
                restoredDeletion.errorMessage == L10n.get("history_error_readonly"),
                "The generic saved deletion key masks a confirmed read-only failure")
    }
    deletion.failure = HistoryFailure(DurableFileCopy.Failure.changedSource)
    require(deletion.errorMessage == L10n.get("transfer_delete_changed"),
            "An actual deletion conflict must keep its original explanation")
    print("PASS persisted read-only deletion renders the exact cause and genuine conflicts retain their diagnosis")
    coded.errorKey = "transfer_nas_reconnect"
    coded.recoveryPath = "/synthetic/recovery"
    coded.state = .paused
    var network = try JSONDecoder().decode(DurableTransferQueue.Job.self, from: JSONEncoder().encode(coded))
    require(network.errorMessage!.hasPrefix(L10n.get("transfer_nas_reconnect")) && network.errorMessage!.contains("/synthetic/recovery"), "coded NAS reconnect lost recovery diagnostics")
    for state: DurableTransferQueue.State in [.queued, .running, .cancelled] {
        network.state = state
        require(network.errorMessage == nil && network.errorKey == "transfer_nas_reconnect",
                "NAS reconnect instruction should be hidden during retry or after final cancellation")
    }
    network.state = .paused
    require(network.errorMessage?.contains("/synthetic/recovery") == true,
            "A paused retry still needs its saved reconnection and recovery guidance")
    print("PASS NAS reconnect guidance follows paused state and is absent during explicit retry")
    print("PASS queue coded ENOSPC persists without language-frozen OS text; DE/EN rerender and NAS recovery details")
}
let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-QueueTests-\(UUID().uuidString)", isDirectory: true)
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: root) }
let source = root.appendingPathComponent("source")
let bytes = Data(repeating: 37, count: 2 * 1024 * 1024)
try bytes.write(to: source)
for changed in [false, true] {
    let area = root.appendingPathComponent(changed ? "changed-nas-receipt" : "missing-nas-receipt")
    let store = area.appendingPathComponent("queue", isDirectory: true)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    let target = area.appendingPathComponent("Published.bin")
    let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: area)
    let published = try NASExclusiveCopy.resume(stage)
    require(published == .completed, "Prepare the committed NAS publication")
    let progress = stage.appendingPathComponent("exclusive-progress-v1.bin")
    let savedProgress = try Data(contentsOf: progress)
    let expected = changed ? Data(repeating: 44, count: bytes.count) : bytes
    if changed { try expected.write(to: target) }
    var job = DurableTransferQueue.Job(source: source.path, destination: target.path, state: .paused, mayHaveStarted: true)
    job.bytes = Int64(bytes.count); job.total = Int64(bytes.count); job.staging = stage.path; job.engine = "nas-exclusive"
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode([job]))
    let index = store.appendingPathComponent("copy-jobs-v1.json")
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": encoded]).write(to: index)
    let queue = DurableTransferQueue(directory: store, activityCheckpoint: { _, activity in
        require(activity.phase != .copying, "Receipt retry must skip the publication engine")
    })
    var observed: [DurableTransferQueue.Job] = []
    queue.changed = { jobs, _, error in require(error == nil, "Receipt queue could not be saved"); observed = jobs }
    queue.control(job.id, .proceed)
    waitFor { observed.first?.state == .completed || observed.first?.state == .failed }
    let result = observed[0]
    require(result.id == job.id && result.state == (changed ? .failed : .completed), "Receipt retry accepted a changed target or lost an unchanged one")
    let receipt = try DurableTransferQueue.completion(result)
    require((receipt != nil) == !changed, "Invalid receipt outcome")
    let retained = try Data(contentsOf: progress)
    let actual = try Data(contentsOf: target)
    let original = try Data(contentsOf: source)
    require(retained == savedProgress && actual == expected && original == bytes,
            "Receipt retry modified the publication or its journal")
}
print("PASS missing NAS receipt resumes directly at verification and refuses a changed publication")
for reason in ["transfer_nas_reconnect", "transfer_volume_reconnect"] {
    let area = root.appendingPathComponent(reason)
    let store = area.appendingPathComponent("queue")
    let target = area.appendingPathComponent("Copy.bin")
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    let stage = try DurableFileCopy.create(source: source, destination: target)
    var copied: Int64 = 0
    let initial = try DurableFileCopy.resume(stage, control: { copied > 0 ? .pause : .proceed },
        progress: { done, _ in copied = done })
    require(initial.state == .paused && copied == 1024 * 1024, "Expected one saved block")
    var job = DurableTransferQueue.Job(source: source.path, destination: target.path, state: .paused, mayHaveStarted: true)
    job.bytes = copied; job.total = Int64(bytes.count); job.staging = stage.path; job.engine = "file"
    job.errorKey = reason
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode([job]))
    let index = store.appendingPathComponent("copy-jobs-v1.json")
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": encoded]).write(to: index)

    let verified = area.appendingPathComponent("VerifiedPrefix.txt")
    let proceed = DispatchSemaphore(value: 0)
    let queue = DurableTransferQueue(directory: store, activityCheckpoint: { _, work in
        if work.phase == .checkingPartial, work.done == work.total, work.done > 0,
           !FileManager.default.fileExists(atPath: verified.path) {
            try? Data().write(to: verified, options: .withoutOverwriting)
            _ = proceed.wait(timeout: .now() + 10)
        }
    })
    var observed: [DurableTransferQueue.Job] = []
    queue.changed = { jobs, _, error in require(error == nil, "Could not read test queue"); observed = jobs }
    queue.refresh()
    waitFor { observed.first?.state == .paused }
    require(observed[0].errorKey == reason, "Unresolved reconnection was hidden at startup")
    queue.control(job.id, .proceed)
    waitFor { observed.first?.state == .running && FileManager.default.fileExists(atPath: verified.path) }
    queue.control(job.id, .pause)
    waitFor { observed.first?.requestedControl == "pause" }
    proceed.signal()
    waitFor { observed.first?.state == .paused }
    require(observed[0].id == job.id && observed[0].bytes == copied && observed[0].errorKey == nil &&
        observed[0].errorMessage == nil && observed[0].completionRecord == nil,
        "A manual pause after successful endpoint checks still claimed reconnect: \(reason)")
    queue.control(job.id, .proceed)
    waitFor { observed.first?.state == .completed }
    let completed = try Data(contentsOf: target)
    require(completed == bytes && observed[0].completionRecord != nil,
        "The original job did not finish identically after manual pause")
}
print("PASS a new manual pause after endpoint verification clears stale NAS and NTFS reconnect guidance; same jobs resume exactly")
for replace in [false, true] {
    let fm = FileManager.default
    let area = root.appendingPathComponent("rebound-before-first-write-\(replace)")
    let target = area.appendingPathComponent("target")
    let original = area.appendingPathComponent("original")
    let destination = target.appendingPathComponent("copy")
    let store = area.appendingPathComponent("queue")
    try fm.createDirectory(at: target, withIntermediateDirectories: true)
    let queue = DurableTransferQueue(directory: store)
    var jobs: [DurableTransferQueue.Job] = []
    queue.changed = { entries, _, error in
        require(error == nil, "rebound fixture queue unavailable")
        jobs = entries
    }
    queue.setForegroundOperationActive(true)
    queue.enqueue(source: source, destination: destination, replace: replace)
    waitFor { jobs.count == 1 && jobs[0].state == .queued }
    let id = jobs[0].id
    queue.control(id, .pause)
    waitFor { jobs[0].state == .paused }
    queue.changed = nil
    try fm.moveItem(at: target, to: original)
    try fm.createDirectory(at: target, withIntermediateDirectories: false)
    let sentinel = target.appendingPathComponent("sentinel")
    let distinct = Data("replacement folder sentinel".utf8)
    try distinct.write(to: sentinel)
    let reopened = DurableTransferQueue(directory: store)
    reopened.changed = { entries, _, error in
        require(error == nil, "rebound fixture queue failed to reopen")
        jobs = entries
    }
    reopened.control(id, .proceed)
    waitFor { [.failed, .completed].contains(jobs[0].state) }
    let replacementEntries = try fm.contentsOfDirectory(atPath: target.path)
    require(replacementEntries == ["sentinel"], "copy wrote to the replacement folder")
    require(jobs[0].state == .failed && jobs[0].errorKey == "transfer_destination_changed",
            "replacement folder needs a distinct localized failure")
    try fm.removeItem(at: sentinel)
    try fm.removeItem(at: target)
    try fm.moveItem(at: original, to: target)
    reopened.control(id, .proceed)
    waitFor { jobs[0].state == .completed }
    let copied = try Data(contentsOf: destination)
    require(jobs[0].id == id && copied == bytes, "restored original did not complete the same job")
    print("PASS an unstarted paused copy rejects a replacement folder after reopening, then resumes with the original (replace=\(replace))")
}
for move in [false, true] {
    let fm = FileManager.default
    let area = root.appendingPathComponent("selected-source-\(move)")
    let folder = area.appendingPathComponent("target")
    let store = area.appendingPathComponent("queue")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let source = area.appendingPathComponent("selected")
    let original = area.appendingPathComponent("original")
    let replacement = area.appendingPathComponent("replacement")
    let target = folder.appendingPathComponent("selected")
    try bytes.write(to: source)
    var info = stat()
    require(lstat(source.path, &info) == 0, "No selected fixture")
    let identity = SelectedFileIdentity(info)
    let first = DurableTransferQueue(directory: store)
    var jobs: [DurableTransferQueue.Job] = []
    first.changed = { items, _, error in require(error == nil, "Cannot create source fixture queue"); jobs = items }
    first.setForegroundOperationActive(true)
    first.enqueue(source: source, destination: target, move: move, replace: move, selectedSource: identity)
    waitFor { jobs.first?.state == .queued }
    let id = jobs[0].id
    first.control(id, .pause)
    waitFor { jobs[0].state == .paused }
    first.changed = nil
    try fm.moveItem(at: source, to: original)
    try bytes.write(to: source)
    let reopened = DurableTransferQueue(directory: store)
    reopened.changed = { items, _, error in require(error == nil, "Cannot reopen source fixture queue"); jobs = items }
    reopened.control(id, .proceed)
    waitFor { [.failed, .completed].contains(jobs[0].state) }
    require(jobs[0].state == .failed && jobs[0].errorKey == "remote_changed" && jobs[0].staging == nil &&
            jobs[0].completionRecord == nil && jobs[0].selectedSource == identity, "Cold queue adopted a replacement source")
    let targetEntries = try fm.contentsOfDirectory(atPath: folder.path)
    let selectedBytes = try Data(contentsOf: source)
    let originalBytes = try Data(contentsOf: original)
    require(targetEntries.isEmpty && selectedBytes == bytes && originalBytes == bytes, "A refused drop mutated data")
    try fm.moveItem(at: source, to: replacement)
    try fm.moveItem(at: original, to: source)
    reopened.control(id, .proceed)
    waitFor { jobs[0].state == .completed }
    let copied = try Data(contentsOf: target)
    let untouched = try Data(contentsOf: replacement)
    require(jobs[0].id == id && copied == bytes && untouched == bytes && fm.fileExists(atPath: source.path) != move,
            "Restored source did not complete the same selected intent")
    print("PASS cold queued drop refuses a byte-identical substitute and resumes the original selection (move=\(move))")
}
// Real engine failure must preserve stable identity and render in the selected
// language after the saved queue is reopened, without serializing host text.
do {
    let language = L10n.currentLanguage
    defer { L10n.currentLanguage = language }
    let area = root.appendingPathComponent("changed-partial-localization")
    try FileManager.default.createDirectory(at: area, withIntermediateDirectories: false)
    let original = area.appendingPathComponent("source"), target = area.appendingPathComponent("target")
    let originalBytes = Data(repeating: 84, count: 3 * 1024 * 1024)
    try originalBytes.write(to: original)
    let stage = try DurableFileCopy.create(source: original, destination: target)
    var copied: Int64 = 0
    let paused = try DurableFileCopy.resume(stage, control: { copied > 0 ? .pause : .proceed }, progress: { done, _ in copied = done })
    require(paused.state == .paused && copied > 0, "partial localization did not pause")
    let payload = stage.appendingPathComponent("payload")
    let fd = open(payload.path, O_RDWR | O_NOFOLLOW); require(fd >= 0, "partial fixture unavailable")
    var byte: UInt8 = 85; require(pwrite(fd, &byte, 1, 0) == 1 && fsync(fd) == 0, "partial fixture mutation failed"); close(fd)
    let modified = try Data(contentsOf: payload)
    let directory = area.appendingPathComponent("queue")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    var job = DurableTransferQueue.Job(source: original.path, destination: target.path)
    job.state = .paused; job.engine = "file"; job.staging = stage.path
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode([job]))
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": encoded])
        .write(to: directory.appendingPathComponent("copy-jobs-v1.json"))
    L10n.currentLanguage = "de"
    let queue = DurableTransferQueue(directory: directory)
    var observed: [DurableTransferQueue.Job] = []
    queue.changed = { current, _, error in require(error == nil, "integrity error store failed"); observed = current }
    queue.refresh(); waitFor({ observed.count == 1 }); queue.control(job.id, .proceed)
    waitFor({ observed[0].state == .failed })
    require(observed[0].failure?.domain == "OpenCommander.DurableFileCopy" && observed[0].failure?.code == 2,
            "real partial failure lost stable coded identity")
    require(observed[0].error == nil && observed[0].errorMessage == L10n.get("transfer_integrity_changed") && observed[0].errorMessage!.contains("Teilkopie"),
            "real partial failure displays raw Swift/host error instead of German explanation")
    let rawStore = try String(contentsOf: directory.appendingPathComponent("copy-jobs-v1.json"), encoding: .utf8)
    require(!rawStore.contains("Teilkopie") && !rawStore.contains("couldn"), "queue persisted a language-frozen diagnostic")
    let sourceAfter = try Data(contentsOf: original), payloadAfter = try Data(contentsOf: payload)
    require(sourceAfter == originalBytes && payloadAfter == modified && !FileManager.default.fileExists(atPath: target.path),
            "integrity refusal changed source/partial or published an unchecked target")
    queue.changed = nil
    L10n.currentLanguage = "en"
    let reopened = DurableTransferQueue(directory: directory)
    var restored: [DurableTransferQueue.Job] = []
    reopened.changed = { current, _, error in require(error == nil, "coded failure reopen failed"); restored = current }
    reopened.refresh(); waitFor({ restored.count == 1 })
    require(restored[0].state == .failed && restored[0].errorMessage == L10n.get("transfer_integrity_changed") && restored[0].errorMessage!.contains("partial copy"),
            "cold error retained German/host language or restarted automatically")
    print("PASS real changed-partial engine failure: stable saved code, DE/EN cold rerender, source/partial unchanged and no unchecked publication")
}
// NAS failures also keep stable identity; a non-DE locale must not silently
// receive the old inline English NAS description or freeze it in the queue.
do {
    let language = L10n.currentLanguage
    defer { L10n.currentLanguage = language }
    let area = root.appendingPathComponent("nas-error-language")
    try FileManager.default.createDirectory(at: area, withIntermediateDirectories: false)
    let original = area.appendingPathComponent("source"), target = area.appendingPathComponent("target")
    let originalBytes = Data(repeating: 73, count: 3 * 1024 * 1024)
    try originalBytes.write(to: original)
    let stage = try NASExclusiveCopy.create(source: original, target: target, journalParent: area)
    var copied: Int64 = 0
    let paused = try NASExclusiveCopy.resume(stage, control: { copied > 0 ? .pause : .proceed }, progress: { copied = $0 })
    require(paused == .paused, "NAS language fixture not paused")
    let fd = open(target.path, O_RDWR | O_NOFOLLOW); require(fd >= 0, "NAS fixture unavailable")
    var byte: UInt8 = 74; require(pwrite(fd, &byte, 1, 0) == 1 && fsync(fd) == 0, "NAS fixture mutation failed"); close(fd)
    let modified = try Data(contentsOf: target)
    let directory = area.appendingPathComponent("queue")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    var job = DurableTransferQueue.Job(source: original.path, destination: target.path)
    job.state = .paused; job.engine = "nas-exclusive"; job.staging = stage.path
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode([job]))
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": encoded])
        .write(to: directory.appendingPathComponent("copy-jobs-v1.json"))
    L10n.currentLanguage = "fr"
    let queue = DurableTransferQueue(directory: directory)
    var observed: [DurableTransferQueue.Job] = []
    queue.changed = { current, _, error in require(error == nil, "NAS language store failed"); observed = current }
    queue.refresh(); waitFor({ observed.count == 1 }); queue.control(job.id, .proceed)
    waitFor({ observed[0].state == .failed })
    require(observed[0].failure?.domain == "OpenCommander.NASExclusiveCopy" && observed[0].failure?.code == 3,
            "real NAS changed-target lost stable identity")
    require(observed[0].error == nil && observed[0].failedTargetReadbackPath == target.path &&
            observed[0].errorMessage!.hasPrefix(L10n.get("transfer_target_readback_failed") + "\n" + target.path),
            "French NAS failure did not identify failed target readback")
    let rawStore = try String(contentsOf: directory.appendingPathComponent("copy-jobs-v1.json"), encoding: .utf8)
    require(!rawStore.contains(L10n.get("transfer_target_readback_failed")) && !rawStore.contains("Transfer stopped"),
            "NAS store froze a translated diagnostic")
    let sourceAfter = try Data(contentsOf: original), targetAfter = try Data(contentsOf: target)
    require(sourceAfter == originalBytes && targetAfter == modified && observed[0].completionRecord == nil,
            "NAS failure changed source/partial or fabricated completion")
    queue.changed = nil
    L10n.currentLanguage = "de"
    let reopened = DurableTransferQueue(directory: directory)
    var restored: [DurableTransferQueue.Job] = []
    reopened.changed = { current, _, error in require(error == nil, "NAS error reopen failed"); restored = current }
    reopened.refresh(); waitFor({ restored.count == 1 })
    require(restored[0].state == .failed &&
            restored[0].errorMessage!.hasPrefix(L10n.get("transfer_target_readback_failed") + "\n" + target.path),
            "cold NAS error lost its specific reason, localized text or target path")
    var unverifiedPath = restored[0]
    unverifiedPath.targetReadbackFailurePath = "../unverified"
    require(unverifiedPath.errorMessage!.hasPrefix(L10n.get("transfer_integrity_changed")) &&
            !unverifiedPath.errorMessage!.contains("../unverified"),
            "an invalid target readback path affected the failure display")
    print("PASS real target readback failure: stable code, exact target path, FR-to-DE cold rerender, preserved files and no completion")
}
do {
    let area = root.appendingPathComponent("receipt-readback-leaf")
    let source = area.appendingPathComponent("source")
    let nested = source.appendingPathComponent("Ordner-日本語")
    let target = area.appendingPathComponent("destination")
    let leaf = target.appendingPathComponent("Ordner-日本語/Prüfung.bin")
    let peer = target.appendingPathComponent("Peer.txt")
    let bytes = Data(repeating: 91, count: 2 * 1024 * 1024)
    let peerBytes = Data("Separate verified file".utf8)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try bytes.write(to: nested.appendingPathComponent("Prüfung.bin"))
    try peerBytes.write(to: source.appendingPathComponent("Peer.txt"))
    let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: area)
    let directory = area.appendingPathComponent("queue")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    var job = DurableTransferQueue.Job(source: source.path, destination: target.path)
    job.state = .paused; job.engine = "nas-exclusive"; job.staging = stage.path
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode([job]))
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": encoded])
        .write(to: directory.appendingPathComponent("copy-jobs-v1.json"))
    let queue = DurableTransferQueue(directory: directory, completionCheckpoint: { _ in
        // Change only our own leaf after transfer verification and before receipt verification.
        let fd = open(leaf.path, O_WRONLY | O_NOFOLLOW)
        require(fd >= 0, "missing own published leaf at receipt boundary")
        defer { close(fd) }
        var changed: UInt8 = 89
        require(pwrite(fd, &changed, 1, 601) == 1 && fsync(fd) == 0, "receipt test could not change its leaf")
    })
    var observed: [DurableTransferQueue.Job] = []
    queue.changed = { jobs, _, error in require(error == nil, "receipt failure queue store failed"); observed = jobs }
    queue.refresh(); waitFor({ observed.count == 1 }); queue.control(job.id, .proceed)
    waitFor({ observed.first?.state == .failed })
    require(observed[0].id == job.id && observed[0].completionRecord == nil &&
            observed[0].checkingReceipt == true && observed[0].failedTargetReadbackPath == leaf.path,
            "NAS receipt readback failed without naming the exact nested output")
    let altered = try Data(contentsOf: leaf), original = try Data(contentsOf: nested.appendingPathComponent("Prüfung.bin"))
    let peerAfter = try Data(contentsOf: peer)
    require(altered[601] == 89 && original == bytes && peerAfter == peerBytes,
            "receipt failure overwrote evidence or changed a peer")
    queue.changed = nil
    let reopened = DurableTransferQueue(directory: directory)
    observed = []
    reopened.changed = { jobs, _, error in require(error == nil, "receipt failure reopen failed"); observed = jobs }
    reopened.refresh(); waitFor({ observed.first?.state == .failed })
    require(observed[0].failedTargetReadbackPath == leaf.path && observed[0].completionRecord == nil,
            "cold reopen did not retain the nested receipt failure path")
    print("PASS NAS completion receipt readback persists the exact nested output and preserves source, target evidence, and peer")
}
do {
    let area = root.appendingPathComponent("nas-directory-verification-pause")
    let source = area.appendingPathComponent("source")
    let target = area.appendingPathComponent("destination")
    let relative = "Ordner-日本語"
    let original = source.appendingPathComponent(relative).appendingPathComponent("Prüfung.txt")
    let copy = target.appendingPathComponent(relative).appendingPathComponent("Prüfung.txt")
    let payload = Data("Own directory verification fixture".utf8)
    try FileManager.default.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
    try payload.write(to: original)
    let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: area)
    let directory = area.appendingPathComponent("queue")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    var job = DurableTransferQueue.Job(source: source.path, destination: target.path)
    job.state = .paused
    job.engine = "nas-exclusive"
    job.staging = stage.path
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode([job]))
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": encoded])
        .write(to: directory.appendingPathComponent("copy-jobs-v1.json"))
    let destinationCheck = TransferDirectoryCheck(side: .destination, relativePath: relative)
    let sourceCheck = TransferDirectoryCheck(side: .source, relativePath: relative)
    let releaseRead = DispatchSemaphore(value: 0)
    let queue = DurableTransferQueue(directory: directory, activityCheckpoint: { _, activity in
        if activity.directoryCheck == destinationCheck {
            require(releaseRead.wait(timeout: .now() + 10) == .success, "Directory read test stalled")
        }
    })
    var observed: [DurableTransferQueue.Job] = []
    var reachedNextRead = false
    queue.changed = { jobs, _, error in
        require(error == nil, "Directory read queue store failed")
        observed = jobs
        if jobs.first?.directoryCheck == sourceCheck { reachedNextRead = true }
    }
    queue.refresh()
    waitFor({ observed.count == 1 })
    queue.control(job.id, .proceed)
    waitFor({ observed.first?.directoryCheck == destinationCheck })
    let started = observed[0].directoryCheckUptime
    require(started != nil && started!.isFinite && started! >= observed[0].activeWorkerUptime!,
            "Held directory read has no live monotonic start time")
    require(observed[0].state == .running && observed[0].isChecking && observed[0].completionRecord == nil,
            "Directory verification was hidden or marked complete during the held read")
    queue.control(job.id, .pause)
    waitFor({ observed.first?.requestedControl == "pause" })
    require(observed[0].state == .running && observed[0].directoryCheck == destinationCheck &&
            observed[0].directoryCheckUptime == started,
            "Pause falsely stopped the worker or hid the pending read")
    let persisted = try Data(contentsOf: directory.appendingPathComponent("copy-jobs-v1.json"))
    require(!String(decoding: persisted, as: UTF8.self).contains("directoryCheckUptime"),
            "A process-local directory wait time leaked into the durable queue")
    releaseRead.signal()
    waitFor({ observed.first?.state == .paused })
    require(!reachedNextRead && observed[0].directoryCheck == nil && observed[0].directoryCheckUptime == nil &&
            observed[0].completionRecord == nil,
            "Paused worker continued into source verification or kept the previous directory")
    queue.changed = nil
    let reopened = DurableTransferQueue(directory: directory)
    observed = []
    var verifiedReceiptDirectory = false
    reopened.changed = { jobs, _, error in
        require(error == nil, "Reopened directory read queue failed")
        observed = jobs
        if jobs.first?.checkingReceipt == true && jobs.first?.directoryCheck == destinationCheck {
            require((jobs.first?.directoryCheckUptime ?? -1) > started!,
                    "Resumed directory verification reused the previous worker time")
            verifiedReceiptDirectory = true
        }
    }
    reopened.refresh()
    waitFor({ observed.first?.state == .paused })
    require(observed[0].id == job.id && observed[0].directoryCheck == nil && observed[0].directoryCheckUptime == nil,
            "Reopen displayed a stale verification directory or wait")
    reopened.control(job.id, .proceed)
    waitFor({ observed.first?.state == .completed })
    let sourceBytes = try Data(contentsOf: original), targetBytes = try Data(contentsOf: copy)
    require(observed[0].id == job.id && observed[0].directoryCheck == nil && observed[0].directoryCheckUptime == nil &&
            observed[0].completionRecord != nil && verifiedReceiptDirectory &&
            sourceBytes == payload && targetBytes == payload,
            "Resumed verification lost the receipt or changed the files")
    print("PASS NAS held directory verification reports the exact side, Unicode path and monotonic wait across Pause and reopen")
}
do {
    let language = L10n.currentLanguage
    defer { L10n.currentLanguage = language }
    let area = root.appendingPathComponent("missing-destination-owner")
    let source = area.appendingPathComponent("source")
    let target = area.appendingPathComponent("destination")
    let relative = "A-日本語/Prüfung.bin"
    let original = source.appendingPathComponent(relative)
    let emitted = target.appendingPathComponent(relative)
    let payload = Data("Intact test copy without its ownership marker".utf8)
    try FileManager.default.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
    try payload.write(to: original)
    try Data(repeating: 19, count: 8192).write(to: source.appendingPathComponent("Z.bin"))
    let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: area)
    var files = 0
    let paused = try NASExclusiveCopy.resume(stage, control: { files == 0 ? .proceed : .pause }, fileProgress: { done, _ in files = done })
    require(paused == .paused && files == 1, "missing owner test did not save the completed leaf")
    require(removexattr(emitted.path, "com.opencommander.publication-claim", XATTR_NOFOLLOW) == 0,
            "could not remove marker from the owned test leaf")
    let directory = area.appendingPathComponent("queue")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    var job = DurableTransferQueue.Job(source: source.path, destination: target.path)
    job.state = .paused; job.engine = "nas-exclusive"; job.staging = stage.path
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode([job]))
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": encoded])
        .write(to: directory.appendingPathComponent("copy-jobs-v1.json"))
    let queue = DurableTransferQueue(directory: directory)
    var observed: [DurableTransferQueue.Job] = []
    queue.changed = { jobs, _, error in require(error == nil, "ownership failure store failed"); observed = jobs }
    L10n.currentLanguage = "fr"
    queue.refresh(); waitFor({ observed.count == 1 }); queue.control(job.id, .proceed)
    waitFor({ observed.first?.state == .failed })
    require(observed[0].failure?.domain == "OpenCommander.NASExclusiveCopy" && observed[0].failure?.code == 7 &&
        observed[0].failedTargetReadbackPath == emitted.path && observed[0].completionRecord == nil,
        "missing NAS ownership was indistinguishable from a byte mismatch and lost the exact target")
    require(observed[0].errorMessage?.hasPrefix(L10n.get("transfer_target_ownership_lost") + "\n" + emitted.path) == true,
            "missing NAS ownership was not localized")
    let preserved = try Data(contentsOf: emitted), sourceAfter = try Data(contentsOf: original)
    require(preserved == payload && sourceAfter == payload && !SafeFileOperations.exists(target.appendingPathComponent("Z.bin")),
            "missing marker modified the source, target, or unwritten sibling")
    queue.changed = nil
    L10n.currentLanguage = "de"
    let reopened = DurableTransferQueue(directory: directory)
    observed = []
    reopened.changed = { jobs, _, error in require(error == nil, "missing owner reopen failed"); observed = jobs }
    reopened.refresh(); waitFor({ observed.first?.state == .failed })
    require(observed[0].id == job.id && observed[0].errorMessage?.hasPrefix(L10n.get("transfer_target_ownership_lost") + "\n" + emitted.path) == true,
            "cold queue lost localized ownership failure or exact leaf")
    print("PASS NAS missing target ownership persists distinct localized reason and exact leaf without modifying the target")
}
for (failureDomain, expectedKey) in [("OpenCommander.FileSafety", "transfer_integrity_changed"), ("OpenCommander.OpaqueFixture", "history_error_generic")] {
    let language = L10n.currentLanguage
    defer { L10n.currentLanguage = language }
    L10n.currentLanguage = "de"
    let area = root.appendingPathComponent("copy-safety-context-" + failureDomain)
    try FileManager.default.createDirectory(at: area, withIntermediateDirectories: false)
    let original = area.appendingPathComponent("source"), target = area.appendingPathComponent("target")
    let ownBytes = Data("Own copy receipt boundary".utf8); try ownBytes.write(to: original)
    let queue = DurableTransferQueue(directory: area.appendingPathComponent("queue"), completionCheckpoint: { _ in
        throw NSError(domain: failureDomain, code: 1,
            userInfo: [NSLocalizedDescriptionKey: "PRIVATE_HOST_TEXT_MUST_NOT_BE_STORED"])
    })
    var observed: [DurableTransferQueue.Job] = []
    queue.changed = { current, _, error in require(error == nil, "copy safety context store failed"); observed = current }
    queue.enqueue(source: original, destination: target)
    waitFor({ observed.first?.state == .failed })
    require(observed[0].error == nil && (observed[0].errorKey == (failureDomain == "OpenCommander.FileSafety" ? expectedKey : nil)) && observed[0].failure?.domain == failureDomain,
            "Copy verification froze host error or used Undo wording")
    require(observed[0].errorMessage!.hasPrefix(L10n.get(expectedKey)) && !observed[0].errorMessage!.contains("Rückgängig"),
            "Copy verification incorrectly claims an Undo operation")
    let after = try Data(contentsOf: original), published = try Data(contentsOf: target)
    require(after == ownBytes && published == ownBytes && observed[0].completionRecord == nil,
            "post-publication failure changed data or claimed a receipt")
    print("PASS Copy failure " + failureDomain + ": saved identity, selected-language context, exact data and no claimed completion")
}
do {
    let area = root.appendingPathComponent("move-cleanup-changed-source")
    try FileManager.default.createDirectory(at: area, withIntermediateDirectories: false)
    let original = area.appendingPathComponent("source"), target = area.appendingPathComponent("destination")
    let old = Data("Original bytes".utf8), changed = Data("Changed source".utf8)
    try old.write(to: original)
    let directory = area.appendingPathComponent("queue")
    let queue = DurableTransferQueue(directory: directory, activityCheckpoint: { _, activity in
        if activity.phase == .moving { try! changed.write(to: original, options: .atomic) }
    })
    var observed: [DurableTransferQueue.Job] = []
    queue.changed = { current, _, error in require(error == nil, "Move cleanup queue store failed"); observed = current }
    queue.enqueue(source: original, destination: target, move: true)
    waitFor({ observed.first?.state == .failed })
    let failed = observed[0]
    let sourceBytes = try Data(contentsOf: original), targetBytes = try Data(contentsOf: target)
    require(sourceBytes == changed && targetBytes == old && failed.completionRecord == nil &&
            failed.recoveryPath != nil && failed.recoveryPath == failed.staging,
            "Failed move cleanup lost data or its recovery path")
    let reopened = DurableTransferQueue(directory: directory)
    var saved: [DurableTransferQueue.Job] = []
    reopened.changed = { current, _, error in require(error == nil, "Move cleanup queue reopen failed"); saved = current }
    reopened.refresh()
    waitFor({ saved.count == 1 })
    require(saved[0].id == failed.id && saved[0].state == .failed && saved[0].recoveryPath == failed.recoveryPath,
            "Failed move recovery detail disappeared after reopen")
    print("PASS Move cleanup conflict shows durable recovery path and never reports false success")
}

// A lost reply after source retention must remain a verifiable move, even
// when Cancel is chosen after reopening the idle queue.
for (name, checkpoint) in [
    ("retained", NASExclusiveCopy.Checkpoint.retainedSource),
    ("before-retention", .willRetainSource),
    ("before-move", nil)
] {
    let area = root.appendingPathComponent("idle-cancel-" + name)
    try FileManager.default.createDirectory(at: area, withIntermediateDirectories: false)
    let original = area.appendingPathComponent("source"), target = area.appendingPathComponent("target")
    try bytes.write(to: original)
    let stage = try NASExclusiveCopy.create(source: original, target: target, journalParent: area, move: true)
    if let checkpoint {
        do {
            _ = try NASExclusiveCopy.resume(stage, fault: { event in
                if event == checkpoint { throw POSIXError(.ENOTCONN) }
            })
            fatalError("retention fault not reached")
        } catch let error as POSIXError { require(error.code == .ENOTCONN, "wrong retention fault") }
    }
    let directory = area.appendingPathComponent("queue")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    var job = DurableTransferQueue.Job(source: original.path, destination: target.path, move: true)
    job.state = .paused; job.engine = "nas-exclusive"; job.staging = stage.path
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode([job]))
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": encoded])
        .write(to: directory.appendingPathComponent("copy-jobs-v1.json"))
    let queue = DurableTransferQueue(directory: directory)
    var observed: [DurableTransferQueue.Job] = []
    queue.changed = { current, _, error in require(error == nil, "idle cancel store failed"); observed = current }
    queue.refresh(); waitFor({ observed.count == 1 }); queue.control(job.id, .cancel)
    waitFor({ [.completed, .cancelled, .failed].contains(observed[0].state) })
    if checkpoint == .retainedSource {
        require(observed[0].state == .completed && observed[0].completionRecord != nil,
                "Idle Cancel hid a committed NAS move without its receipt/Undo")
        let undo = try JSONDecoder().decode(FileUndoRecord.self, from: observed[0].completionRecord!)
        try undo.undo(move: true)
        let restored = try Data(contentsOf: original)
        require(restored == bytes, "Idle Cancel reconciliation Undo lost original source")
    } else {
        require(observed[0].state == .cancelled && !FileManager.default.fileExists(atPath: target.path), "Idle Cancel began an uncommitted copy")
        let restored = try Data(contentsOf: original)
        require(restored == bytes, "Idle Cancel changed original source")
        require(observed[0].nasCancelPending == false, "Settled NAS cancellation was not recorded")
        queue.changed = nil
        let reopened = DurableTransferQueue(directory: directory)
        var saved: [DurableTransferQueue.Job] = []
        reopened.changed = { jobs, _, error in require(error == nil, "Settled cancel reopen failed"); saved = jobs }
        reopened.refresh(); waitFor({ saved.count == 1 })
        require(saved[0].state == .cancelled && saved[0].nasCancelPending == false,
                "Reopen resurrected an already settled NAS cancellation")
    }
    print("PASS idle NAS Cancel \(name) reconciles exact source and destination")
}
let store = root.appendingPathComponent("state")
do {
    let fm = FileManager.default
    let area = root.appendingPathComponent("offline-nas-visible-file")
    try fm.createDirectory(at: area, withIntermediateDirectories: false)
    let source = area.appendingPathComponent("source"), target = area.appendingPathComponent("target")
    let data = Data(repeating: 66, count: 1024 * 1024 + 19)
    try data.write(to: source)
    let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: area)
    var copied: Int64 = 0
    let paused = try NASExclusiveCopy.resume(stage, control: { copied == 0 ? .proceed : .pause }, progress: { copied = $0 })
    require(paused == .paused && fm.fileExists(atPath: target.path), "Visible NAS partial missing")
    let detached = area.appendingPathComponent("disconnected")
    try fm.moveItem(at: stage, to: detached)
    let directory = area.appendingPathComponent("queue")
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    var job = DurableTransferQueue.Job(source: source.path, destination: target.path)
    job.state = .paused; job.engine = "nas-exclusive"; job.staging = stage.path
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode([job]))
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": encoded])
        .write(to: directory.appendingPathComponent("copy-jobs-v1.json"))
    let queue = DurableTransferQueue(directory: directory)
    var observed: [DurableTransferQueue.Job] = []
    queue.changed = { jobs, _, error in require(error == nil, "NAS visible cancel store failed"); observed = jobs }
    queue.refresh(); waitFor({ observed.count == 1 })
    queue.control(job.id, .cancel)
    waitFor({ observed[0].state == .paused && observed[0].cancellationPending && observed[0].failure != nil })
    require(observed[0].statusKey == "transfer_cancel_recovery" && !observed[0].canForget,
            "Unavailable NAS recovery was marked terminal")
    try fm.moveItem(at: detached, to: stage)
    queue.control(job.id, .proceed)
    waitFor({ observed[0].state == .cancelled })
    let after = try Data(contentsOf: source)
    require(observed[0].filePayloadDiscarded == true && observed[0].canForget &&
            observed[0].statusKey == "transfer_cancelled_no_data" && observed[0].bytes == 0 &&
            observed[0].completionRecord == nil && !fm.fileExists(atPath: target.path) && after == data,
            "NAS cancellation did not retire only its visible output")
    print("PASS NAS visible-file queue Cancel remains pending offline and removes only owned target on explicit retry")
}
// Cancel a real staged file while its destination is unavailable. Restore it
// after reopening the queue, with a foreign object beside the private payload.
do {
    let area = root.appendingPathComponent("offline-file-cancel")
    let fm = FileManager.default
    try fm.createDirectory(at: area, withIntermediateDirectories: false)
    let source = area.appendingPathComponent("source"), target = area.appendingPathComponent("target")
    let contents = Data(repeating: 37, count: 1024 * 1024 + 31)
    try contents.write(to: source)
    let stage = try DurableFileCopy.create(source: source, destination: target)
    var copied: Int64 = 0
    let paused = try DurableFileCopy.resume(stage, control: { copied == 0 ? .proceed : .pause },
                                             progress: { bytes, _ in copied = bytes })
    require(paused.state == .paused && paused.bytes == 1024 * 1024, "Owned file did not pause")
    let foreign = stage.appendingPathComponent("unrelated.txt")
    try Data("foreign fixture".utf8).write(to: foreign)
    let disconnected = area.appendingPathComponent("temporarily-unavailable")
    try fm.moveItem(at: stage, to: disconnected)
    let directory = area.appendingPathComponent("queue")
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    var job = DurableTransferQueue.Job(source: source.path, destination: target.path)
    job.state = .paused; job.engine = "file"; job.staging = stage.path; job.bytes = paused.bytes
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode([job]))
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": encoded])
        .write(to: directory.appendingPathComponent("copy-jobs-v1.json"))
    let queue = DurableTransferQueue(directory: directory)
    var observed: [DurableTransferQueue.Job] = []
    queue.changed = { current, _, error in require(error == nil, "File cancel store failed"); observed = current }
    queue.refresh(); waitFor({ observed.count == 1 })
    queue.control(job.id, .cancel)
    waitFor({ observed[0].state == .paused && observed[0].fileCancelPending == true && observed[0].failure != nil })
    require(observed[0].statusKey == "transfer_cancel_recovery" && queue.conflicts(writing: [target]),
            "Unavailable file cancel lost its status or reservation")
    queue.changed = nil
    try fm.moveItem(at: disconnected, to: stage)
    let payload = stage.appendingPathComponent("payload"), replacement = area.appendingPathComponent("other-payload")
    try fm.moveItem(at: payload, to: replacement)
    try Data("substituted".utf8).write(to: payload)
    let reopened = DurableTransferQueue(directory: directory)
    var restored: [DurableTransferQueue.Job] = []
    reopened.changed = { current, _, error in require(error == nil, "File cancel reopen failed"); restored = current }
    reopened.refresh(); waitFor({ restored.count == 1 })
    require(restored[0].state == .paused && restored[0].fileCancelPending == true, "Reopen lost file cancel intent")
    reopened.control(job.id, .proceed)
    waitFor({ restored[0].state == .paused && restored[0].failure?.code == DurableFileCopy.Failure.changedPartial.rawValue })
    let substituted = try Data(contentsOf: payload)
    require(substituted == Data("substituted".utf8), "Cancellation removed a foreign payload")
    try fm.removeItem(at: payload)
    try fm.moveItem(at: replacement, to: payload)
    reopened.control(job.id, .proceed)
    waitFor({ restored[0].state == .cancelled })
    let sourceAfter = try Data(contentsOf: source), foreignAfter = try Data(contentsOf: foreign)
    require(restored[0].filePayloadDiscarded == true && restored[0].fileCancelPending == nil && restored[0].bytes == 0 &&
            restored[0].statusKey == "transfer_cancelled_no_data" && restored[0].completionRecord == nil &&
            !fm.fileExists(atPath: payload.path) && !fm.fileExists(atPath: target.path) &&
            sourceAfter == contents && foreignAfter == Data("foreign fixture".utf8),
            "Owned cancellation did not clean exactly its partial data")
    let replay = try DurableFileCopy.resume(stage, control: { .cancel }, discardCancelledPayload: true)
    require(replay.state == .cancelled && replay.payloadDiscarded && !fm.fileExists(atPath: target.path),
            "Cleanup retry after deleting payload was not idempotent")
    print("PASS offline file cancellation survives reopen, refuses foreign payload, removes only verified partial and replays safely")
}
for containsUnrelatedFile in [false, true] {
    let fm = FileManager.default
    let area = root.appendingPathComponent("offline-tree-cancel-\(containsUnrelatedFile)")
    let source = area.appendingPathComponent("source"), target = area.appendingPathComponent("target")
    try fm.createDirectory(at: source, withIntermediateDirectories: true)
    let leaf = source.appendingPathComponent("Only.bin")
    let data = Data(repeating: 81, count: 2 * 1024 * 1024)
    try data.write(to: leaf)
    let stage = try DurableTreeTransfer.create(source: source, destination: target, move: false, replace: false)
    var copied: Int64 = 0
    let paused = try DurableTreeTransfer.resume(stage, control: { copied == 0 ? .proceed : .pause },
                                                progress: { count, _ in copied = count })
    require(paused.state == .paused, "Tree was not interrupted")
    let journal = try DurableTreeTransfer.inspect(stage)
    let child = URL(fileURLWithPath: journal.entries.first(where: { $0.path == "Only.bin" })!.stage!)
    let unrelated = child.appendingPathComponent("Keep.txt")
    let unrelatedData = Data("Unexpected test file".utf8)
    if containsUnrelatedFile { try unrelatedData.write(to: unrelated) }
    let detached = area.appendingPathComponent("detached")
    try fm.moveItem(at: stage, to: detached)
    let directory = area.appendingPathComponent("queue")
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    var job = DurableTransferQueue.Job(source: source.path, destination: target.path)
    job.state = .running; job.engine = "tree"; job.staging = stage.path; job.requestedControl = "cancel"
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode([job]))
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": encoded])
        .write(to: directory.appendingPathComponent("copy-jobs-v1.json"))
    let queue = DurableTransferQueue(directory: directory)
    var observed: [DurableTransferQueue.Job] = []
    queue.changed = { jobs, _, error in require(error == nil, "Tree cancel store failed"); observed = jobs }
    queue.refresh(); waitFor({ observed.count == 1 })
    require(observed[0].state == .paused && observed[0].cancellationPending, "Cold tree cancel intent was lost")
    queue.control(job.id, .proceed)
    waitFor({ observed[0].state == .paused && observed[0].failure != nil })
    require(observed[0].statusKey == "transfer_cancel_recovery", "Offline tree cleanup falsely completed")
    try fm.moveItem(at: detached, to: stage)
    queue.control(job.id, .proceed)
    waitFor({ observed[0].state == .cancelled })
    let after = try Data(contentsOf: leaf)
    require(!fm.fileExists(atPath: child.appendingPathComponent("payload").path) &&
            !fm.fileExists(atPath: target.path) && after == data && observed[0].completionRecord == nil,
            "Tree cancellation did not clean only the original private leaf")
    if containsUnrelatedFile {
        let received = try Data(contentsOf: unrelated)
        require(received == unrelatedData && observed[0].filePayloadDiscarded != true,
                "Unrelated data was removed or hidden by a metadata-only cancellation")
        print("PASS tree cancellation preserves unrelated files alongside the internal checkpoint")
    } else {
        require(observed[0].filePayloadDiscarded == true && observed[0].statusKey == "transfer_cancelled_no_data",
                "Retained checkpoint metadata was incorrectly reported as partial transfer data")
        print("PASS saved tree cancellation cleans the private partial and distinguishes retained checkpoint metadata")
    }
}
do {
    let area = root.appendingPathComponent("cancel-before-staging")
    let directory = area.appendingPathComponent("queue")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let source = area.appendingPathComponent("source")
    let target = area.appendingPathComponent("disconnected/target")
    try bytes.write(to: source)
    var job = DurableTransferQueue.Job(source: source.path, destination: target.path)
    job.state = .running
    job.workPhase = .planning
    job.mayHaveStarted = true
    job.requestedControl = "cancel"
    let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode([job]))
    let journal = directory.appendingPathComponent("copy-jobs-v1.json")
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": saved]).write(to: journal)
    let queue = DurableTransferQueue(directory: directory)
    var observed: [DurableTransferQueue.Job] = []
    queue.changed = { current, _, error in require(error == nil, "Planning Cancel reopen failed"); observed = current }
    queue.refresh()
    waitFor({ observed.count == 1 })
    require(observed[0].id == job.id && observed[0].state == .cancelled &&
            observed[0].statusKey == "transfer_cancelled_no_data" &&
            observed[0].requestedControl == nil && observed[0].completionRecord == nil,
            "Cold planning Cancel lost the user's saved intent")
    let persisted = try JSONSerialization.jsonObject(with: Data(contentsOf: journal)) as? [String: Any]
    require((persisted?["jobs"] as? [[String: Any]])?.first?["state"] as? String == "cancelled",
            "Cold planning Cancel was not persisted")
    let retained = try Data(contentsOf: source)
    require(retained == bytes && !FileManager.default.fileExists(atPath: target.deletingLastPathComponent().path),
            "Cold planning Cancel changed the source or touched the unavailable target")
    print("PASS cold reopen completes saved planning Cancel before staging and without target access")
}
// The old queue could save the UI's Cancel request before it saved the
// worker outcome. Reopening that snapshot must reconcile, never copy.
do {
    let area = root.appendingPathComponent("active-cancel-reopen")
    try FileManager.default.createDirectory(at: area, withIntermediateDirectories: false)
    let original = area.appendingPathComponent("source"), target = area.appendingPathComponent("target")
    try bytes.write(to: original)
    let stage = try NASExclusiveCopy.create(source: original, target: target, journalParent: area)
    let directory = area.appendingPathComponent("queue")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    var job = DurableTransferQueue.Job(source: original.path, destination: target.path)
    job.state = .running; job.engine = "nas-exclusive"; job.staging = stage.path; job.requestedControl = "cancel"
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode([job]))
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": encoded])
        .write(to: directory.appendingPathComponent("copy-jobs-v1.json"))
    let queue = DurableTransferQueue(directory: directory)
    var observed: [DurableTransferQueue.Job] = []
    queue.changed = { current, _, error in require(error == nil, "Interrupted Cancel reopen failed"); observed = current }
    queue.refresh(); waitFor({ observed.count == 1 })
    require(observed[0].state == .paused && observed[0].nasCancelPending == true &&
            observed[0].statusKey == "transfer_cancel_recovery" && !observed[0].canForget,
            "Interrupted Cancel reopened as an ordinary copy")
    require(queue.conflicts(writing: [target]), "Interrupted Cancel lost its target reservation")
    queue.controlAll(.proceed)
    waitFor({ [.cancelled, .completed, .failed].contains(observed[0].state) })
    require(observed[0].state == .cancelled && observed[0].nasCancelPending == false &&
            observed[0].completionRecord == nil && !FileManager.default.fileExists(atPath: target.path),
            "Reconciliation copied or falsely completed an interrupted Cancel")
    let retained = try Data(contentsOf: original)
    require(retained == bytes, "Reconciliation altered the source")
    print("PASS cold reopen preserves saved active NAS Cancel; Resume All reconciles without copying or a false receipt")
}
// An unavailable recovery stage must not turn an uncertain move into a
// terminal cancelled card. Cold reopening retries cancellation, never copying.
do {
    let area = root.appendingPathComponent("idle-cancel-unavailable")
    try FileManager.default.createDirectory(at: area, withIntermediateDirectories: false)
    let original = area.appendingPathComponent("source"), target = area.appendingPathComponent("target")
    try bytes.write(to: original)
    let stage = try NASExclusiveCopy.create(source: original, target: target, journalParent: area, move: true)
    do {
        _ = try NASExclusiveCopy.resume(stage, fault: { if $0 == .retainedSource { throw POSIXError(.ENOTCONN) } })
        fatalError("retention fault not reached")
    } catch let error as POSIXError { require(error.code == .ENOTCONN, "wrong retention fault") }
    let absent = area.appendingPathComponent("temporarily-unavailable-stage")
    try FileManager.default.moveItem(at: stage, to: absent)
    let directory = area.appendingPathComponent("queue")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    var job = DurableTransferQueue.Job(source: original.path, destination: target.path, move: true)
    job.state = .paused; job.engine = "nas-exclusive"; job.staging = stage.path
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode([job]))
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": encoded])
        .write(to: directory.appendingPathComponent("copy-jobs-v1.json"))
    let queue = DurableTransferQueue(directory: directory)
    var observed: [DurableTransferQueue.Job] = []
    queue.changed = { current, _, error in require(error == nil, "missing stage store failed"); observed = current }
    queue.refresh(); waitFor({ observed.count == 1 }); queue.control(job.id, .cancel)
    waitFor({ observed[0].state == .paused && observed[0].errorMessage != nil })
    require(observed[0].nasCancelPending == true && observed[0].statusKey == "transfer_cancel_recovery" &&
            !observed[0].canForget && observed[0].completionRecord == nil,
            "Uncertain Cancel lost retry intent or fabricated completion")
    require(queue.conflicts(writing: [original, target]), "Uncertain Cancel released mutation reservations")
    queue.changed = nil
    try FileManager.default.moveItem(at: absent, to: stage)
    let reopened = DurableTransferQueue(directory: directory)
    var restored: [DurableTransferQueue.Job] = []
    reopened.changed = { current, _, error in require(error == nil, "cancel cold reopen failed"); restored = current }
    reopened.refresh(); waitFor({ restored.count == 1 })
    require(restored[0].state == .paused && restored[0].nasCancelPending == true && restored[0].completionRecord == nil,
            "Cold reopen started cancellation automatically or lost its intent")
    reopened.control(job.id, .proceed); waitFor({ restored[0].state == .completed })
    let undo = try JSONDecoder().decode(FileUndoRecord.self, from: restored[0].completionRecord!)
    try undo.undo(move: true)
    let returned = try Data(contentsOf: original)
    require(returned == bytes, "Cold Cancel reconciliation Undo changed source")
    print("PASS unavailable NAS Cancel remains reserved/retryable across cold reopen; explicit reconciliation restores exact Undo")
}
do {
    let directory = root.appendingPathComponent("disconnected-nas-queue")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    let missingMount = URL(fileURLWithPath: "/Volumes/OpenCommander-QA-Offline-\(UUID().uuidString)")
    let targetParent = missingMount.appendingPathComponent("TestDirectory")
    let stage = targetParent.appendingPathComponent(".OpenCommanderExclusive-\(UUID().uuidString)")
    var job = DurableTransferQueue.Job(source: source.path, destination: targetParent.appendingPathComponent("Copy").path)
    job.state = .paused
    job.engine = "nas-exclusive"
    job.staging = stage.path
    job.bytes = 4096
    job.total = Int64(bytes.count)
    let index = directory.appendingPathComponent("copy-jobs-v1.json")
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode([job]))
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": encoded]).write(to: index)

    let queue = DurableTransferQueue(directory: directory)
    var observed: [DurableTransferQueue.Job] = []
    queue.changed = { current, _, error in require(error == nil, "offline NAS queue failed to persist"); observed = current }
    queue.refresh()
    waitFor { observed.count == 1 }
    queue.control(job.id, .proceed)
    waitFor { observed[0].errorMessage != nil }
    let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: index)) as! [String: Any]
    let persisted = (saved["jobs"] as! [[String: Any]])[0]
    let sourceUnchanged = try Data(contentsOf: source) == bytes
    require(observed[0].state == .paused && observed[0].errorKey == "transfer_nas_reconnect" &&
            persisted["state"] as? String == "paused" && persisted["staging"] as? String == stage.path &&
            observed[0].bytes == job.bytes && observed[0].completionRecord == nil &&
            sourceUnchanged && !FileManager.default.fileExists(atPath: missingMount.path),
            "Offline NAS retry must preserve the journal and source, report reconnect and leave the mount absent")
    print("PASS retry with the NAS mount absent preserves the same checkpoint and reports reconnect without creating a local target")
    for staged in [false, true] {
        let bareMount = root.appendingPathComponent("bare-smb-\(staged)", isDirectory: true)
        let localSubstitute = bareMount.appendingPathComponent("TestDirectory", isDirectory: true)
        try FileManager.default.createDirectory(at: localSubstitute, withIntermediateDirectories: true)
        let alternateQueue = root.appendingPathComponent("alternate-smb-queue-\(staged)", isDirectory: true)
        try FileManager.default.createDirectory(at: alternateQueue, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        var detached = DurableTransferQueue.Job(source: source.path, destination: localSubstitute.appendingPathComponent("Copy").path)
        detached.state = .paused
        detached.smbTargetMount = bareMount.path
        if staged {
            detached.engine = "nas-exclusive"
            detached.staging = localSubstitute.appendingPathComponent(stage.lastPathComponent).path
            detached.bytes = 4096
        }
        let snapshots = try JSONSerialization.jsonObject(with: JSONEncoder().encode([detached]))
        try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": snapshots])
            .write(to: alternateQueue.appendingPathComponent("copy-jobs-v1.json"))
        let coordinator = CommanderTransferCoordinator(limit: 1, owners: [.local])
        let claimLock = NSLock()
        var claimResolutions = 0
        let reconnect = DurableTransferQueue(directory: alternateQueue, coordinator: coordinator, claimResolutionCheckpoint: { _ in
            claimLock.withLock { claimResolutions += 1 }
        })
        var latest: DurableTransferQueue.Job?
        reconnect.changed = { entries, _, error in require(error == nil, "detached SMB queue failed to persist"); latest = entries.first }
        reconnect.refresh()
        waitFor { latest?.id == detached.id }
        reconnect.control(detached.id, .proceed)
        waitFor { latest?.errorMessage != nil }
        require(latest?.state == .paused && latest?.errorKey == "transfer_nas_reconnect" && latest?.staging == detached.staging &&
                latest?.smbTargetMount == bareMount.path && latest?.bytes == detached.bytes && latest?.completionRecord == nil,
                "Detached SMB mount outside /Volumes did not retain resumable state")
        require(claimLock.withLock { claimResolutions == 0 } && coordinator.activeCount == 0,
                "A known detached SMB mount reached path resolution or claimed a copy slot")
        let untouchedSubstitute = try FileManager.default.contentsOfDirectory(atPath: localSubstitute.path).isEmpty
        require(untouchedSubstitute, "Detached SMB job wrote into the bare local mount directory")
    }
    print("PASS detached SMB mounts outside /Volumes request reconnect before path resolution, planning or stage replay and never write locally")
    let planningDirectory = root.appendingPathComponent("disconnected-nas-planning")
    try FileManager.default.createDirectory(at: planningDirectory, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    var unfinishedPlan = job
    unfinishedPlan.id = UUID()
    unfinishedPlan.staging = nil
    unfinishedPlan.bytes = 0
    unfinishedPlan.engine = nil
    unfinishedPlan.nasPlanningVolumes = .init(source: nil, target: "smb://fixture/Original")
    let planningIndex = planningDirectory.appendingPathComponent("copy-jobs-v1.json")
    let planningJobs = try JSONSerialization.jsonObject(with: JSONEncoder().encode([unfinishedPlan]))
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": planningJobs]).write(to: planningIndex)
    let planningQueue = DurableTransferQueue(directory: planningDirectory)
    var plan: DurableTransferQueue.Job?
    planningQueue.changed = { jobs, _, error in require(error == nil, "offline NAS planning store failed"); plan = jobs.first }
    planningQueue.refresh()
    waitFor { plan?.id == unfinishedPlan.id && plan?.state == .paused }
    planningQueue.control(unfinishedPlan.id, .proceed)
    waitFor { plan?.errorMessage != nil }
    require(plan?.id == unfinishedPlan.id && plan?.state == .paused &&
            plan?.errorKey == "transfer_nas_reconnect" && plan?.staging == nil && plan?.completionRecord == nil &&
            plan?.nasPlanningVolumes == unfinishedPlan.nasPlanningVolumes &&
            plan?.bytes == 0 && !FileManager.default.fileExists(atPath: missingMount.path),
            "Disconnected NAS planning failed to preserve the resumable intent or attempted publication")
    print("PASS NAS planning interruption stays resumable before a checkpoint exists; no fallback output")
    let substitute = root.appendingPathComponent("local-substitute-for-smb", isDirectory: true)
    try FileManager.default.createDirectory(at: substitute, withIntermediateDirectories: false)
    let replacementDirectory = root.appendingPathComponent("smb-plan-replacement-queue", isDirectory: true)
    try FileManager.default.createDirectory(at: replacementDirectory, withIntermediateDirectories: false)
    unfinishedPlan.destination = substitute.appendingPathComponent("Copy").path
    let replacementIndex = replacementDirectory.appendingPathComponent("copy-jobs-v1.json")
    let replacementJobs = try JSONSerialization.jsonObject(with: JSONEncoder().encode([unfinishedPlan]))
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": replacementJobs]).write(to: replacementIndex)
    let replacementQueue = DurableTransferQueue(directory: replacementDirectory)
    var replacement: DurableTransferQueue.Job?
    replacementQueue.changed = { jobs, _, error in require(error == nil, "wrong SMB planning destination store failed"); replacement = jobs.first }
    replacementQueue.refresh()
    waitFor { replacement?.id == unfinishedPlan.id && replacement?.state == .paused }
    replacementQueue.control(unfinishedPlan.id, .proceed)
    waitFor { replacement?.state == .failed }
    let substituteContents = try FileManager.default.contentsOfDirectory(atPath: substitute.path)
    require(replacement?.failure == HistoryFailure(DurableFileCopy.Failure.targetVolumeChanged) &&
            replacement?.nasPlanningVolumes == unfinishedPlan.nasPlanningVolumes &&
            replacement?.staging == nil && substituteContents.isEmpty,
            "A different volume at the planned SMB target must not receive payload or staging")
    print("PASS a cold stage-less SMB plan refuses a local substitute without writing anything")
    queue.control(job.id, .cancel)
    waitFor {
        guard observed[0].state == .paused && observed[0].cancellationPending,
              let data = try? Data(contentsOf: index),
              let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let jobs = saved["jobs"] as? [[String: Any]], let savedJob = jobs.first else { return false }
        return savedJob["state"] as? String == "paused" && savedJob["nasCancelPending"] as? Bool == true
    }
    require(observed[0].id == job.id && observed[0].staging == stage.path &&
            observed[0].errorKey == "transfer_nas_reconnect" && !observed[0].canForget &&
            observed[0].completionRecord == nil && queue.conflicts(writing: [source]) &&
            !FileManager.default.fileExists(atPath: missingMount.path),
            "Offline NAS Cancel must reserve recovery paths until explicitly reconciled")
    let sourceAfterCancellation = try Data(contentsOf: source)
    require(sourceAfterCancellation == bytes, "Offline NAS Cancel changed the original file")
    print("PASS Cancel with the NAS mount absent persists recovery intent and preserves the original bytes")
}
// A saved engine stage must never override the outer queue's reserved paths.
for engine in ["file", "tree", "nas-exclusive"] {
    let area = root.appendingPathComponent("stage-binding-" + engine)
    try FileManager.default.createDirectory(at: area, withIntermediateDirectories: false)
    let expectedSource = area.appendingPathComponent("expected-source")
    let otherSource = area.appendingPathComponent("other-source")
    let expectedTarget = area.appendingPathComponent("expected-target")
    let otherTarget = area.appendingPathComponent("other-target")
    try bytes.write(to: expectedSource); try Data("different staged intent".utf8).write(to: otherSource)
    let stage: URL
    switch engine {
    case "tree": stage = try DurableTreeTransfer.create(source: otherSource, destination: otherTarget, move: false, replace: false)
    case "nas-exclusive": stage = try NASExclusiveCopy.create(source: otherSource, target: otherTarget, journalParent: area)
    default: stage = try DurableFileCopy.create(source: otherSource, destination: otherTarget)
    }
    var job = DurableTransferQueue.Job(source: expectedSource.path, destination: expectedTarget.path)
    job.state = .paused; job.engine = engine; job.staging = stage.path
    let directory = area.appendingPathComponent("queue")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode([job]))
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": encoded])
        .write(to: directory.appendingPathComponent("copy-jobs-v1.json"))
    let queue = DurableTransferQueue(directory: directory)
    var observed: [DurableTransferQueue.Job] = []
    queue.changed = { current, _, error in require(error == nil, "stage-binding store failed"); observed = current }
    queue.refresh(); waitFor({ observed.count == 1 })
    queue.control(job.id, .proceed)
    waitFor({ [.failed, .completed].contains(observed[0].state) })
    require(observed[0].state == .failed, "Queue executed a stage belonging to different reserved paths: " + engine)
    require(!FileManager.default.fileExists(atPath: otherTarget.path) && !FileManager.default.fileExists(atPath: expectedTarget.path), "Mismatched stage mutated a public target")
    let preservedSource = try Data(contentsOf: expectedSource)
    require(preservedSource == bytes, "Mismatched stage changed expected source")
    print("PASS resumed " + engine + " stage rejects different outer queue intent before publication")
}
do {
    let folderRoot = root.appendingPathComponent("folder-deletion")
    try FileManager.default.createDirectory(at: folderRoot, withIntermediateDirectories: false)
    let external = folderRoot.appendingPathComponent("outside.txt")
    let outside = Data("Outside target must never be followed or changed\n".utf8)
    try outside.write(to: external)
    for scenario in ["unchanged", "edited-child", "added-child", "cancel-proof", "pause-proof", "cancel-staged-proof"] {
        let area = folderRoot.appendingPathComponent(scenario)
        try FileManager.default.createDirectory(at: area, withIntermediateDirectories: false)
        let source = area.appendingPathComponent("Selected")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("Nested/Empty"), withIntermediateDirectories: true)
        let original = Data("Original child\n".utf8)
        let child = source.appendingPathComponent("Nested/child.txt")
        try original.write(to: child)
        try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("outside-link").path, withDestinationPath: external.path)
        try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("cycle-link").path, withDestinationPath: source.path)
        let admission = try SafeFileOperations.snapshot(source)
        let gate = DispatchSemaphore(value: 0), entered = DispatchSemaphore(value: 0)
        let gateLock = NSLock(); var blockOnce = ["cancel-proof", "pause-proof", "cancel-staged-proof"].contains(scenario)
        let directory = area.appendingPathComponent("queue")
        let blocker = try savePausedCopy(from: source, to: area.appendingPathComponent("NeverCopied"), in: directory)
        let queue = DurableTransferQueue(directory: directory, controlCheckpoint: { job in
            guard job.isDeletion else { return }
            if scenario == "cancel-staged-proof" {
                guard job.deletionProofPending != true,
                      !FileManager.default.fileExists(atPath: source.path),
                      FileManager.default.fileExists(atPath: source.deletingLastPathComponent().appendingPathComponent(".OpenCommanderUndo-" + job.id.uuidString + "/items/" + source.lastPathComponent).path) else { return }
            } else { guard job.deletionProofPending == true else { return } }
            gateLock.lock(); let block = blockOnce; blockOnce = false; gateLock.unlock()
            if block { entered.signal(); _ = gate.wait(timeout: .now() + 10) }
        })
        var jobs: [DurableTransferQueue.Job] = []; var updates = 0
        queue.changed = { current, _, error in require(error == nil, "folder proof admission failed"); jobs = current; updates += 1 }
        queue.refresh()
        waitFor({ jobs.count == 1 && jobs[0].state == .paused })
        queue.enqueueDeletion(source: source, toTrash: false)
        waitFor({ jobs.count == 2 }); let deletion = jobs[1].id
        if scenario == "cancel-proof" || scenario == "pause-proof" {
            require(entered.wait(timeout: .now() + 5) == .success, "folder proof never started")
            queue.control(deletion, scenario == "pause-proof" ? .pause : .cancel)
            waitFor({ jobs[1].state == (scenario == "pause-proof" ? .paused : .cancelled) })
            let before = updates; gate.signal()
            waitFor({ updates > before })
            require(jobs[0].state == .paused, "cancel proof started unrelated paused job")
            let after = try SafeFileOperations.snapshot(source)
            require(after == admission, "cancel proof changed source tree")
            if scenario == "pause-proof" {
                queue.changed = nil
                let reopened = DurableTransferQueue(directory: area.appendingPathComponent("queue"))
                var restored: [DurableTransferQueue.Job] = []
                reopened.changed = { current, _, error in require(error == nil, "paused proof reopen failed"); restored = current }
                reopened.refresh(); waitFor({ restored.count == 2 })
                require(restored.allSatisfy { $0.state == .paused } && restored[1].deletionProofPending == true,
                        "interrupted admission proof lost its explicit pause or restarted automatically")
                reopened.control(deletion, .proceed)
                waitFor({ restored[1].deletionProof != nil && restored[1].state == .queued })
                reopened.control(blocker, .cancel); waitFor({ restored[1].state == .completed })
                try FileManager.default.moveItem(at: URL(fileURLWithPath: restored[1].destination), to: source)
                let returned = try SafeFileOperations.snapshot(source)
                require(returned == admission, "resumed folder proof/restore changed source tree")
            } else {
                queue.control(blocker, .cancel); waitFor({ jobs[0].state == .cancelled })
            }
        } else {
            waitFor({ jobs[1].deletionProof != nil && jobs[1].deletionProofPending == false })
            require(jobs[1].state == .queued && jobs[1].statusKey == "transfer_waiting_paths", "proved folder ignored reservation")
            if scenario == "edited-child" {
                let attributes = try FileManager.default.attributesOfItem(atPath: child.path)
                try Data("Modified child\n".utf8).write(to: child)
                try FileManager.default.setAttributes([.modificationDate: attributes[.modificationDate]!], ofItemAtPath: child.path)
            } else if scenario == "added-child" {
                try Data("New child\n".utf8).write(to: source.appendingPathComponent("added.txt"))
            }
            let requestedVersion = try SafeFileOperations.snapshot(source)
            queue.control(blocker, .cancel)
            if scenario == "cancel-staged-proof" {
                require(entered.wait(timeout: .now() + 5) == .success, "post-rename folder proof never reached checkpoint")
                queue.control(deletion, .cancel)
                waitFor({ jobs[1].requestedControl == "cancel" })
                gate.signal(); waitFor({ jobs[1].state == .cancelled })
                let returned = try SafeFileOperations.snapshot(source)
                require(returned == admission && jobs[1].staging == nil, "cancelled staged proof did not restore exact source or claimed retained payload")
            } else if scenario == "unchanged" {
                waitFor({ jobs[1].state == .completed })
                require(!FileManager.default.fileExists(atPath: source.path), "unchanged folder not removed")
                let target = URL(fileURLWithPath: jobs[1].destination)
                let retained = try SafeFileOperations.snapshot(target)
                require(retained == admission, "folder recovery differs from original proof")
                try FileManager.default.moveItem(at: target, to: source)
                let restored = try SafeFileOperations.snapshot(source)
                require(restored == admission, "folder restore changed tree")
            } else {
                waitFor({ jobs[1].state == .failed })
                let after = try SafeFileOperations.snapshot(source)
                require(after == requestedVersion, "changed folder was deleted or altered")
            }
        }
        let untouchedOutside = try Data(contentsOf: external)
        require(untouchedOutside == outside, "folder proof followed/mutated external symlink target")
        print("PASS folder deferred deletion " + scenario + ": recursive proof, empty dirs, symlink/cycle non-following and reserved-path safety")
    }
}
do {
    let deletionRoot = root.appendingPathComponent("deferred-deletion")
    try FileManager.default.createDirectory(at: deletionRoot, withIntermediateDirectories: false)
    for scenario in ["cancel", "replace", "edit", "restart", "restart-pipe", "receipt-name", "retry"] {
        let directory = deletionRoot.appendingPathComponent(scenario)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let source = directory.appendingPathComponent(scenario == "receipt-name" ? "deletion-receipt.json" : "selected.txt")
        let original = Data("Original selected entry\n".utf8)
        try original.write(to: source, options: .withoutOverwriting)
        let privateTrash = directory.appendingPathComponent("own-simulated-trash")
        try FileManager.default.createDirectory(at: privateTrash, withIntermediateDirectories: false)
        let callLock = NSLock(); var handlerCalls = 0
        let handler: (URL, Bool, UUID) throws -> URL = { staged, trash, id in
            require(trash, "Trash intent changed")
            require(staged.lastPathComponent == source.lastPathComponent, "staging lost original filename")
            callLock.lock(); handlerCalls += 1; callLock.unlock()
            if scenario == "retry", handlerCalls == 1 { throw POSIXError(.EIO) }
            let target = privateTrash.appendingPathComponent(id.uuidString)
            try FileManager.default.moveItem(at: staged, to: target)
            return target
        }
        let queueDirectory = directory.appendingPathComponent("queue")
        let copyID = try savePausedCopy(from: source, to: directory.appendingPathComponent("never-published-copy"),
                                        in: queueDirectory)
        let deletionQueue = DurableTransferQueue(directory: queueDirectory, deletionHandler: handler)
        var snapshot: [DurableTransferQueue.Job] = []
        deletionQueue.changed = { jobs, _, error in require(error == nil, "deletion queue admission failed"); snapshot = jobs }
        deletionQueue.refresh()
        waitFor({ snapshot.count == 1 && snapshot[0].state == .paused })
        deletionQueue.enqueueDeletion(source: source, toTrash: true)
        waitFor({ snapshot.count == 2 })
        let deleteID = snapshot[1].id
        waitFor({ snapshot[1].statusKey == "transfer_waiting_paths" })
        require(snapshot[1].isDeletion && snapshot[1].state == .queued, "delete did not wait on paused reservation")
        let untouched = try Data(contentsOf: source)
        require(untouched == original, "waiting deletion changed source")
        if scenario == "cancel" {
            deletionQueue.control(deleteID, .cancel)
            waitFor({ snapshot[1].state == .cancelled })
            deletionQueue.control(copyID, .cancel)
            waitFor({ snapshot[0].state == .cancelled })
            let after = try Data(contentsOf: source)
            require(after == original, "cancelled queued deletion removed source")
            callLock.lock(); let calls = handlerCalls; callLock.unlock()
            require(calls == 0, "cancelled queued deletion invoked mutator")
        } else if scenario == "replace" || scenario == "edit" {
            if scenario == "replace" { try FileManager.default.moveItem(at: source, to: directory.appendingPathComponent("preserved-original")) }
            let changed = Data("Different replacement or changed content\n".utf8)
            try changed.write(to: source)
            deletionQueue.control(copyID, .cancel)
            waitFor({ snapshot[1].state == .failed })
            let after = try Data(contentsOf: source)
            require(after == changed, "deferred deletion removed changed/replaced entry")
            callLock.lock(); let calls = handlerCalls; callLock.unlock()
            require(calls == 0, "changed entry reached mutator")
        } else if scenario == "restart" || scenario == "restart-pipe" {
            deletionQueue.changed = nil
            let resumed = DurableTransferQueue(directory: queueDirectory, deletionHandler: handler)
            var restored: [DurableTransferQueue.Job] = []
            resumed.changed = { jobs, _, error in require(error == nil, "restore deletion store failure"); restored = jobs }
            resumed.refresh(); waitFor({ restored.count == 2 })
            require(restored.allSatisfy { $0.state == .paused }, "restored deletion auto-started")
            resumed.control(deleteID, .proceed)
            waitFor({ restored[1].statusKey == "transfer_waiting_paths" })
            resumed.control(copyID, .cancel)
            waitFor({ restored[1].state == .completed })
            require(!FileManager.default.fileExists(atPath: source.path), "released deletion did not remove original")
            let retained = try Data(contentsOf: URL(fileURLWithPath: restored[1].destination))
            require(retained == original, "released deletion lost recovery contents")
            resumed.changed = nil
            // Reproduce death after the per-job receipt but before final queue
            // publication; a new file at the old path must never be deleted.
            let journal = queueDirectory.appendingPathComponent("copy-jobs-v1.json")
            var saved = try JSONSerialization.jsonObject(with: Data(contentsOf: journal)) as! [String: Any]
            var savedJobs = saved["jobs"] as! [[String: Any]]
            savedJobs[1]["state"] = "running"; saved["jobs"] = savedJobs
            try JSONSerialization.data(withJSONObject: saved).write(to: journal, options: .atomic)
            let newcomer = Data("New independent file at original path\n".utf8)
            try newcomer.write(to: source, options: .withoutOverwriting)
            let receipt = URL(fileURLWithPath: restored[1].staging!).appendingPathComponent("deletion-receipt.json")
            let savedReceipt = directory.appendingPathComponent("HeldReceipt.json")
            if scenario == "restart-pipe" {
                try FileManager.default.moveItem(at: receipt, to: savedReceipt)
                require(mkfifo(receipt.path, 0o600) == 0, "Could not create owned deletion receipt pipe")
            }
            let receiptQueue = DurableTransferQueue(directory: queueDirectory, deletionHandler: handler)
            var replay: [DurableTransferQueue.Job] = []
            receiptQueue.changed = { jobs, _, error in require(error == nil, "receipt reopen failed"); replay = jobs }
            receiptQueue.refresh(); waitFor({ replay.count == 2 })
            receiptQueue.control(deleteID, .proceed)
            if scenario == "restart-pipe" {
                waitFor({ replay[1].state == .failed }, timeout: 5)
                var info = stat()
                require(lstat(receipt.path, &info) == 0 && info.st_mode & S_IFMT == S_IFIFO, "Refusal modified receipt pipe")
                let originalRecovery = try Data(contentsOf: URL(fileURLWithPath: restored[1].destination))
                let replacement = try Data(contentsOf: source)
                require(originalRecovery == original && replacement == newcomer, "Invalid receipt affected owned recovery or source")
                try FileManager.default.removeItem(at: receipt)
                try FileManager.default.moveItem(at: savedReceipt, to: receipt)
                receiptQueue.control(deleteID, .proceed)
            }
            waitFor({ replay[1].state == .completed })
            let after = try Data(contentsOf: source)
            require(after == newcomer, "receipt replay deleted a new source entry")
            callLock.lock(); let calls = handlerCalls; callLock.unlock()
            require(calls == 1, "receipt replay repeated deletion")
        } else {
            deletionQueue.control(copyID, .cancel)
            if scenario == "retry" {
                waitFor({ snapshot[1].state == .failed })
                require(snapshot[1].recoveryPath == snapshot[1].staging, "failed staged deletion lacks recovery path")
                require(!FileManager.default.fileExists(atPath: source.path), "failed handler lost expected staged state")
                let payload = URL(fileURLWithPath: snapshot[1].staging!).appendingPathComponent("items/" + source.lastPathComponent)
                let retained = try Data(contentsOf: payload)
                require(retained == original, "failed handler lost staged original")
                deletionQueue.control(deleteID, .proceed)
            }
            waitFor({ snapshot[1].state == .completed })
            let retained = try Data(contentsOf: URL(fileURLWithPath: snapshot[1].destination))
            require(retained == original, "receipt-like source name corrupted journal")
        }
        print("PASS deferred deletion " + scenario + ": own simulated Trash only, source identity, waiting, control and recovery evidence")
    }
    let source = deletionRoot.appendingPathComponent("private-recovery.txt")
    let original = Data("Reversible private deletion\n".utf8)
    try original.write(to: source, options: .withoutOverwriting)
    let actual = DurableTransferQueue(directory: deletionRoot.appendingPathComponent("actual-private-queue"))
    var result: [DurableTransferQueue.Job] = []
    actual.changed = { jobs, _, error in require(error == nil, "actual private deletion admission failed"); result = jobs }
    let removalBatch = UUID()
    actual.enqueueDeletion(source: source, toTrash: false, batchID: removalBatch)
    waitFor({ result.first?.state == .completed })
    require(!FileManager.default.fileExists(atPath: source.path), "default private deletion did not remove selected entry")
    require(result[0].deletionBatchID == removalBatch, "queued removal lost group identity")
    guard let record = try DurableTransferQueue.completion(result[0]) else { fatalError("missing removal proof") }
    require(record.deletionBatchID == removalBatch && record.deletionToSystemTrash == false, "completion lost removal group/origin")
    var tamperedGroup = result[0]; tamperedGroup.deletionBatchID = UUID()
    do { _ = try DurableTransferQueue.completion(tamperedGroup); fatalError("receipt accepted substituted removal group") }
    catch { }
    var tamperedOrigin = result[0]; tamperedOrigin.deleteToTrash = true
    do { _ = try DurableTransferQueue.completion(tamperedOrigin); fatalError("receipt accepted substituted removal origin") }
    catch { }
    try record.verifyUnchangedDestination()
    let retained = try Data(contentsOf: record.destination)
    require(retained == original, "default private recovery changed bytes")
    try FileManager.default.moveItem(at: record.destination, to: source)
    let restored = try Data(contentsOf: source)
    require(restored == original, "private deletion restore changed bytes")
    print("PASS default private deferred deletion keeps exact undo destination and verifies restoration")
    let previewSource = deletionRoot.appendingPathComponent("preview-selection.txt")
    let movedOriginal = deletionRoot.appendingPathComponent("original-preview-selection.txt")
    let replacement = Data("Replacement at the same path\n".utf8)
    try original.write(to: previewSource, options: .withoutOverwriting)
    let displayedIdentity = try DurableTransferQueue.DeletionIdentity.read(previewSource)
    try FileManager.default.moveItem(at: previewSource, to: movedOriginal)
    try replacement.write(to: previewSource, options: .withoutOverwriting)
    let previewQueue = DurableTransferQueue(directory: deletionRoot.appendingPathComponent("preview-selection-queue"))
    var previewJobs: [DurableTransferQueue.Job] = [], previewError: String?
    previewQueue.changed = { jobs, _, error in previewJobs = jobs; previewError = error }
    previewQueue.enqueueDeletion(source: previewSource, toTrash: false, expectedIdentity: displayedIdentity)
    waitFor({ previewError == "transfer_delete_admission_failed" })
    let intactOriginal = try Data(contentsOf: movedOriginal)
    let intactReplacement = try Data(contentsOf: previewSource)
    require(previewJobs.isEmpty && intactOriginal == original && intactReplacement == replacement,
            "stale preview deletion changed an unrelated file")
    let currentIdentity = try DurableTransferQueue.DeletionIdentity.read(previewSource)
    previewQueue.enqueueDeletion(source: previewSource, toTrash: false, expectedIdentity: currentIdentity)
    waitFor({ previewJobs.first?.state == .completed })
    require(previewError == nil && !FileManager.default.fileExists(atPath: previewSource.path),
            "current preview identity could not be deleted")
    print("PASS stale preview deletion rejects a replacement before queue admission; current identity can be recycled")
    let duplicateSource = deletionRoot.appendingPathComponent("duplicate-request.txt")
    try original.write(to: duplicateSource, options: .withoutOverwriting)
    let duplicate = DurableTransferQueue(directory: deletionRoot.appendingPathComponent("duplicate-queue"))
    var duplicateJobs: [DurableTransferQueue.Job] = [], duplicateError: String?
    duplicate.changed = { jobs, _, error in duplicateJobs = jobs; duplicateError = error }
    duplicate.setForegroundOperationActive(true)
    duplicate.enqueue(source: duplicateSource, destination: deletionRoot.appendingPathComponent("duplicate-never-copied"))
    waitFor({ duplicateJobs.count == 1 })
    let blockerID = duplicateJobs[0].id
    duplicate.control(blockerID, .pause); waitFor({ duplicateJobs[0].state == .paused })
    duplicate.enqueueDeletion(source: duplicateSource, toTrash: true)
    waitFor({ duplicateJobs.count == 2 })
    duplicate.enqueueDeletion(source: duplicateSource, toTrash: true)
    waitFor({ duplicateError == "transfer_delete_already_queued" })
    require(duplicateJobs.count == 2, "duplicate deletion admitted another mutator")
    duplicate.control(duplicateJobs[1].id, .cancel)
    waitFor({ duplicateJobs[1].state == .cancelled && duplicateError == nil })
    duplicate.control(blockerID, .cancel); waitFor({ duplicateJobs[0].state == .cancelled })
    let unchanged = try Data(contentsOf: duplicateSource)
    require(unchanged == original, "duplicate/cancel flow mutated source")
    require(L10n.get("transfer_queue") != "transfer_queue", "transfer queue status has no translation")
    print("PASS duplicate pending deletion refused; cancel clears transient admission error and preserves original; queue title localized")
}
do {
    var copy = DurableTransferQueue.Job(source: "/synthetic/source", destination: "/synthetic/copy")
    copy.state = .paused
    let move = DurableTransferQueue.Job(source: copy.source, destination: "/synthetic/moved", move: true)
    let independent = DurableTransferQueue.Job(source: "/synthetic/other", destination: "/synthetic/other-copy")
    let waiting = DurableTransferQueue.presentationSnapshot([copy, move, independent])
    require(waiting[1].statusKey == "transfer_waiting_paths", "overlapping paused reservation has no waiting explanation")
    require(waiting[1].blockingTransferIDs == [copy.id.uuidString], "waiting details do not identify reserved owner")
    require(waiting[2].blockingTransferIDs == [], "capacity wait invented path owner")
    require(waiting[2].statusKey == "transfer_queued", "independent queued transfer falsely claims path conflict")
    copy.state = .running
    require(DurableTransferQueue.presentationSnapshot([copy, move])[1].statusKey == "transfer_waiting_paths", "running reservation unexplained")
    copy.state = .cancelled
    let released = DurableTransferQueue.presentationSnapshot([copy, waiting[1]])
    require(released[1].blockingTransferIDs == [], "released path retained obsolete owner identity")
    require(released[1].statusKey == "transfer_queued", "stale path explanation survives reservation release")
    var pausedMove = waiting[1]; pausedMove.state = .paused
    require(pausedMove.statusKey == "transfer_paused", "stale waiting annotation hides explicit pause")
    print("PASS current queued overlap reason, independent capacity wait, release clears stale reason and explicit pause remains visible")
}
do {
    let fixture = root.appendingPathComponent("failed-reservation")
    try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false)
    let original = fixture.appendingPathComponent("Source.txt")
    let independent = fixture.appendingPathComponent("Independent.txt")
    let bytes = Data("Recoverable test contents".utf8)
    try bytes.write(to: original)
    try bytes.write(to: independent)
    let store = fixture.appendingPathComponent("Queue")
    let id = try savePausedCopy(from: original, to: fixture.appendingPathComponent("Copy.txt"), in: store)
    let index = store.appendingPathComponent("copy-jobs-v1.json")
    var saved = try JSONSerialization.jsonObject(with: Data(contentsOf: index)) as! [String: Any]
    var jobs = saved["jobs"] as! [[String: Any]]
    jobs[0]["state"] = "failed"
    saved["jobs"] = jobs
    try JSONSerialization.data(withJSONObject: saved).write(to: index)
    let queue = DurableTransferQueue(directory: store)
    var current: [DurableTransferQueue.Job] = []
    queue.changed = { snapshot, _, error in require(error == nil, "failed reservation store"); current = snapshot }
    queue.enqueueDeletion(source: original, toTrash: false)
    queue.enqueueDeletion(source: independent, toTrash: false)
    waitFor { current.count == 3 && current[2].state == .completed }
    require(current[0].state == .failed && current[1].state == .queued &&
            current[1].blockingTransferIDs == [id.uuidString], "failed recovery did not explain the blocked deletion")
    require(FileManager.default.fileExists(atPath: original.path) &&
            !FileManager.default.fileExists(atPath: independent.path), "failed recovery did not isolate the affected path")
    queue.control(id, .cancel)
    waitFor { current[0].state == .cancelled && current[1].state == .completed }
    let recovered = try Data(contentsOf: URL(fileURLWithPath: current[1].destination))
    require(recovered == bytes, "released deletion did not preserve its recovery bytes")
    print("PASS a failed transfer reserves recovery paths, permits independent deletion and releases only on Cancel")
}
do {
    let gate = DispatchSemaphore(value: 0)
    let entered = DispatchSemaphore(value: 0)
    let gateLock = NSLock()
    var firstCheckpoint = true
    let controls = DurableTransferQueue(directory: root.appendingPathComponent("control-race"), controlCheckpoint: { _ in
        gateLock.lock(); let first = firstCheckpoint; firstCheckpoint = false; gateLock.unlock()
        if first { entered.signal(); _ = gate.wait(timeout: .now() + 10) }
    })
    var snapshot: [DurableTransferQueue.Job] = []
    var updates = 0
    controls.changed = { jobs, _, error in
        require(error == nil, "control-race store failure")
        snapshot = jobs; updates += 1
    }
    let output = root.appendingPathComponent("control-race-output")
    controls.enqueue(source: source, destination: output)
    waitFor({ snapshot.first?.state == .running })
    require(entered.wait(timeout: .now() + 5) == .success, "worker never reached controllable checkpoint")
    let id = snapshot[0].id
    controls.control(id, .cancel)
    waitFor({ snapshot.first?.requestedControl == "cancel" })
    controls.control(id, .pause); controls.control(id, .pause)
    controls.control(id, .proceed); controls.control(id, .proceed)
    controls.controlAll(.pause)
    let before = updates
    controls.refresh()
    waitFor({ updates > before })
    require(snapshot.first?.requestedControl == "cancel", "late pause/resume downgraded an accepted cancellation")
    gate.signal()
    waitFor({ snapshot.first?.state == .cancelled })
    require(!FileManager.default.fileExists(atPath: output.path), "cancelled transition published final output")
    let unchanged = try Data(contentsOf: source)
    require(unchanged == bytes, "control transition changed source")
    print("PASS accepted cancellation survives stale repeated pause/resume/global pause; one worker, no publication, source exact")
}
do {
    let area = root.appendingPathComponent("cancel-after-tree-publication")
    try FileManager.default.createDirectory(at: area, withIntermediateDirectories: false)
    let source = area.appendingPathComponent("source"), target = area.appendingPathComponent("target")
    let previous = Data("previous queue destination".utf8)
    try bytes.write(to: source)
    try previous.write(to: target)
    let store = area.appendingPathComponent("queue")
    let gate = DispatchSemaphore(value: 0)
    let published = DispatchSemaphore(value: 0)
    let queue = DurableTransferQueue(directory: store, activityCheckpoint: { _, activity in
        if activity.phase == .moving {
            published.signal()
            _ = gate.wait(timeout: .now() + 10)
        }
    })
    var observed: [DurableTransferQueue.Job] = []
    queue.changed = { current, _, error in require(error == nil, "Published move queue failed"); observed = current }
    queue.enqueue(source: source, destination: target, move: true, replace: true)
    waitFor({ observed.first?.state == .running })
    require(published.wait(timeout: .now() + 5) == .success, "Move never reached the source retirement boundary")
    let id = observed[0].id
    queue.control(id, .cancel)
    waitFor({ observed.first?.requestedControl == "cancel" })
    gate.signal()
    waitFor({ observed.first?.state == .completed })
    let reopened = DurableTransferQueue(directory: store)
    var restored: [DurableTransferQueue.Job] = []
    reopened.changed = { current, _, error in require(error == nil, "Published copy reopen failed"); restored = current }
    reopened.refresh()
    waitFor({ restored.count == 1 })
    require(restored[0].id == id && restored[0].retainedPublishedCopy == true, "Published copy outcome was lost on reopen")
    guard case .copy(let records) = try DurableTransferQueue.historyOperation(restored[0]), records.count == 1 else {
        fatalError("Retained publication was not recorded as Copy")
    }
    try records[0].undo(move: false)
    let originalAfter = try Data(contentsOf: source), targetAfter = try Data(contentsOf: target)
    require(originalAfter == bytes && targetAfter == previous, "Published copy Undo lost the original or previous destination")
    print("PASS late tree move Cancel keeps source and publishes durable Copy History with exact replacement Undo")
}
let queue = DurableTransferQueue(directory: store)
var jobs: [DurableTransferQueue.Job] = []
var observedLimit = 0
var maximumRunning = 0
queue.changed = { snapshot, limit, error in
    require(error == nil, "queue storage failed: \(error ?? "")")
    jobs = snapshot; observedLimit = limit
    maximumRunning = max(maximumRunning, snapshot.filter { $0.state == .running }.count)
}
queue.setLimit(2)
queue.enqueue(source: source, destination: root.appendingPathComponent("copy"))
queue.enqueue(source: source, destination: root.appendingPathComponent("copy"))
queue.enqueue(source: source, destination: root.appendingPathComponent("independent"))
waitFor({ jobs.count == 3 && jobs.allSatisfy { $0.state == .completed } })
require(maximumRunning == 2, "parallel scheduling or limit failed")
require(Set(jobs.map(\.destination)).count == 3, "pending filename collision")
for job in jobs { let data = try Data(contentsOf: URL(fileURLWithPath: job.destination)); require(data == bytes, "copy mismatch") }
require(jobs.allSatisfy { $0.filesDone == 1 && $0.filesTotal == 1 }, "regular-file queue counters missing")
print("PASS persisted queue, two independent copies, pending-name allocation and parallel limit")
let id = jobs[0].id
require(jobs.allSatisfy(\.compact), "new jobs must start as single compact rows")
queue.compact(id); queue.setLimit(4)
waitFor({ observedLimit == 4 && jobs.first(where: { $0.id == id })?.compact == false })
let reopened = DurableTransferQueue(directory: store)
var recovered: [DurableTransferQueue.Job] = []
var recoveredLimit = 0
reopened.changed = { snapshot, limit, error in require(error == nil, "reopen failed"); recovered = snapshot; recoveredLimit = limit }
reopened.refresh()
waitFor({ recovered.count == 3 })
require(recoveredLimit == 4 && recovered.first(where: { $0.id == id })?.compact == false, "card/limit persistence")
require(recovered.allSatisfy { $0.filesDone == 1 && $0.filesTotal == 1 }, "file counters lost across queue restart")
var a = DurableTransferQueue.Job(source: "/a/source", destination: "/b/photo.jpg")
let b = DurableTransferQueue.Job(source: "/b/photo.jpg", destination: "/c/result")
require(DurableTransferQueue.overlaps(a, b), "write/read overlap missed")
let c = DurableTransferQueue.Job(source: "/d/source", destination: "/b/photo (2).jpg")
require(DurableTransferQueue.overlaps(a, c), "keep-both filename family overlap missed")
a.destination = "/x/independent"
require(!DurableTransferQueue.overlaps(a, c), "unrelated jobs blocked")
print("PASS persisted compact cards/parallelism and write/read/filename-family locks")
for prefix in ["tmp", "var", "etc"] {
    for source in ["/\(prefix)/source", "/private/\(prefix)/source/"] {
        var paused = DurableTransferQueue.Job(source: source, destination: "/private/\(prefix)/target/")
        paused.state = .paused
        for request in ["/\(prefix)/source", "/private/\(prefix)/source/", "/\(prefix)/source/child"] {
            require(DurableTransferQueue.pathConflicts(requested: request, writing: true, job: paused), "Paused source alias mutation escaped reservation")
            require(!DurableTransferQueue.pathConflicts(requested: request, writing: false, job: paused), "Independent source read unnecessarily blocked")
        }
        require(DurableTransferQueue.pathConflicts(requested: "/\(prefix)/target", writing: false, job: paused), "Reserved target alias read escaped")
        require(!DurableTransferQueue.pathConflicts(requested: "/\(prefix)/source-other", writing: true, job: paused), "Path-prefix neighbour incorrectly blocked")
        require(DurableTransferQueue.pathConflicts(requested: "/", writing: true, job: paused), "Root ancestor reservation missed")
        let mutation = DurableTransferQueue.Job(source: "/\(prefix)/source", destination: "/unrelated", move: true)
        require(DurableTransferQueue.overlaps(paused, mutation), "Scheduler aliases bypass paused source lock")
    }
}
print("PASS paused queue source/target locks across macOS private aliases, trailing slashes, descendants and scheduler comparisons")
var checking = DurableTransferQueue.Job(source: "/source", destination: "/target")
checking.state = .running; checking.bytes = 75; checking.total = 100
checking.workPhase = .verifying; checking.checkedBytes = 2; checking.checkingTotal = 8
require(checking.progressFraction == 0.25 && checking.bytes == 75, "verification overwrites copied bytes or uses copy progress")
checking.state = .paused
require(!checking.isChecking && checking.progressFraction == 0.75 && checking.bytes == 75,
        "paused verification must show durable copied bytes, not the unfinished verification percentage")
checking.state = .running
require(checking.isChecking && checking.progressFraction == 0.25, "resumed verification lost its distinct live progress")
print("PASS paused verification reports durable copy progress; active verification remains distinct")
require(checking.statusKey == "transfer_phase_verifying", "verification caption absent")
checking.requestedControl = "pause"; checking.controlRequestedAt = Date()
require(checking.statusKey == "transfer_pausing" && checking.state == .running, "pending pause falsely reports worker paused")
checking.requestedControl = "cancel"
require(checking.statusKey == "transfer_cancelling", "pending cancellation not explicit")
checking.state = .completed
require(checking.progressFraction == 1 && checking.statusKey == "transfer_completed" && !checking.isChecking, "completed status retains pending/verification caption")
print("PASS independent verification percentage, stable copied bytes and truthful pending pause/cancel status")
var prefixMeter = DurableTransferQueue.Job(source: "/source", destination: "/target")
prefixMeter.engine = "file"; prefixMeter.state = .paused; prefixMeter.bytes = 40; prefixMeter.total = 256
let savedFraction = prefixMeter.progressFraction
prefixMeter.state = .running; prefixMeter.workPhase = .checkingPartial
prefixMeter.checkingTotal = 40
for checked in [0, 7, 40] as [Int64] {
    prefixMeter.checkedBytes = checked
    require(prefixMeter.showsOverallProgress && prefixMeter.progressFraction == savedFraction
        && prefixMeter.checkingFraction == Float(checked) / 40 && prefixMeter.statusKey == "transfer_phase_checkingPartial",
        "the verification fraction of a saved prefix replaced overall file progress")
}
prefixMeter.workPhase = .copying
require(!prefixMeter.isChecking && prefixMeter.progressFraction == savedFraction,
        "finishing the prefix check moved the file copy meter")
print("PASS regular-file resume retains overall copy progress while saved-prefix verification advances separately")
var treeMeter = DurableTransferQueue.Job(source: "/tree", destination: "/target")
treeMeter.engine = "tree"; treeMeter.state = .running; treeMeter.bytes = 25; treeMeter.total = 100
treeMeter.workPhase = .verifying; treeMeter.checkedBytes = 8; treeMeter.checkingTotal = 8
require(treeMeter.isChecking && treeMeter.checkingFraction == 1 && treeMeter.progressFraction == 0.25,
        "completed leaf verification replaces whole-tree progress")
require(treeMeter.statusKey == "transfer_phase_verifying_data", "tree verification is not labelled as current file")
treeMeter.workPhase = .copying
require(treeMeter.progressFraction == 0.25, "whole-tree progress jumps backwards between leaf phases")
treeMeter.workPhase = .checkingPartial; treeMeter.checkedBytes = 2
require(treeMeter.progressFraction == 0.25 && treeMeter.checkingFraction == 0.25 && treeMeter.statusKey == "transfer_phase_checking_data",
        "tree partial check confuses copied and checked counters")
treeMeter.bytes = 100; treeMeter.state = .paused
require(treeMeter.progressFraction < 1, "unpublished paused tree appears completed")
treeMeter.state = .completed
require(treeMeter.progressFraction == 1 && !treeMeter.isChecking, "published tree does not report actual completion")
print("PASS tree meter retains overall bytes across per-file copy/verification phases; leaf check remains separate; only published completion reaches100%")
var metered = DurableTransferQueue.Job(source: "/source", destination: "/target")
metered.state = .running; metered.workPhase = .copying; metered.total = 10000
metered.activeSince = Date(timeIntervalSinceReferenceDate: 100)
metered.bytes = 5000 // Saved bytes are a baseline, never new throughput.
var meter = TransferRateEstimator()
require(meter.observe(metered, uptime: 10) == nil, "resume invented a throughput before a fresh sample")
metered.bytes = 6000
let measured = meter.observe(metered, uptime: 11)
require(measured?.bytesPerSecond == 1000 && measured?.remaining == 4, "rate or remaining time includes resumed bytes")
require(meter.observe(metered, uptime: 14) == nil, "stalled transfer retains a fixed ETA")
metered.state = .paused
require(meter.observe(metered, uptime: 15) == nil, "paused transfer reports live speed")
metered.state = .running; metered.activeSince = Date(timeIntervalSinceReferenceDate: 200)
require(meter.observe(metered, uptime: 20) == nil, "resume uses stale timing samples")
metered.bytes = 7000
require(meter.observe(metered, uptime: 21)?.bytesPerSecond == 1000, "fresh resumed rate incorrect")
metered.workPhase = .verifying
require(meter.observe(metered, uptime: 22) == nil, "verification is falsely reported as copy throughput")
metered.workPhase = .copying
require(meter.observe(metered, uptime: 23) == nil, "copy restart includes verification duration")
metered.bytes = 8000
require(meter.observe(metered, uptime: 24)?.bytesPerSecond == 1000, "new copying phase rate")
metered.bytes = 100
require(meter.observe(metered, uptime: 25) == nil, "regressing checkpoint reports unsafe negative speed")
metered.bytes = 1100
require(meter.observe(metered, uptime: 26)?.bytesPerSecond == 1000, "rate cannot recover after checkpoint reset")
require(meter.observe(metered, uptime: .nan) == nil, "invalid monotonic time accepted")
metered.bytes = metered.total
require(metered.progressFraction < 1 && Int(metered.progressFraction * 100) == 99, "100 percent before publication")
metered.state = .paused
require(metered.progressFraction < 1, "paused unpublished file reports100%")
metered.state = .completed
require(metered.progressFraction == 1, "confirmed completion not100%")
print("PASS live monotonic rate and ETA exclude saved bytes, pause, verification, stalls and clock/checkpoint resets;100% only after completion")
do {
    var tree = DurableTransferQueue.Job(source: "/synthetic/tree", destination: "/synthetic/output")
    tree.state = .running; tree.engine = "nas-exclusive"; tree.workPhase = .copying
    tree.total = 900; tree.filesTotal = 3; tree.filesDone = 0
    var estimator = TransferRateEstimator()
    require(estimator.observe(tree, uptime: 100) == nil, "tree invented speed before writing bytes")
    tree.bytes = 300; tree.workPhase = .verifying
    let measured = estimator.observe(tree, uptime: 101)
    require(measured?.bytesPerSecond == 300 && measured?.remaining == nil,
            "interleaved tree verification discarded copy speed or invented an ETA")
    tree.filesDone = 1; tree.bytes = 600; tree.workPhase = .copying
    require(estimator.observe(tree, uptime: 102)?.bytesPerSecond == 300, "next tree leaf lost its rate history")
    tree.workPhase = .verifying
    require(estimator.observe(tree, uptime: 105) == nil, "stalled tree retained a live speed")
    tree.bytes = 900; tree.filesDone = 3
    require(estimator.observe(tree, uptime: 106) == nil, "final tree verification reported copy speed")
    print("PASS tree speed survives interleaved leaf checks, clears on stalls and final verification, and avoids a fixed ETA")
}
do {
    let area = root.appendingPathComponent("tree-estimate")
    let source = area.appendingPathComponent("source")
    let target = area.appendingPathComponent("target")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    let names = (1...8).map { "File\($0).bin" }
    let bytes = Data(repeating: 61, count: 64 * 1024)
    for name in names { try bytes.write(to: source.appendingPathComponent(name)) }
    let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: area)
    let store = area.appendingPathComponent("queue")
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: false)
    var job = DurableTransferQueue.Job(source: source.path, destination: target.path)
    job.state = .paused; job.engine = "nas-exclusive"; job.staging = stage.path
    let stored = try JSONSerialization.jsonObject(with: JSONEncoder().encode([job]))
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": stored])
        .write(to: store.appendingPathComponent("copy-jobs-v1.json"))
    let release = DispatchSemaphore(value: 0)
    var copyingEvents = 0
    let queue = DurableTransferQueue(directory: store, activityCheckpoint: { _, activity in
        guard activity.phase == .copying else { return }
        copyingEvents += 1
        // The queue reports one copying event before the engine starts its leaves.
        if copyingEvents == 2 || copyingEvents == 4 {
            require(release.wait(timeout: .now() + 10) == .success, "tree progress fixture was not released")
        }
    })
    var observed: DurableTransferQueue.Job?
    queue.changed = { jobs, _, error in
        require(error == nil, "tree estimate queue failed"); observed = jobs.first
    }
    queue.control(job.id, .proceed)
    func copyingSnapshot(files: Int) -> DurableTransferQueue.Job {
        waitFor({
            if observed?.workPhase == .copying, observed?.filesDone == files,
               observed?.bytes == Int64(files * bytes.count), observed?.filesTotal == names.count { return true }
            queue.refresh()
            return false
        }, timeout: 8)
        return observed!
    }
    var estimator = TransferRateEstimator()
    require(estimator.observe(copyingSnapshot(files: 0), uptime: 100) == nil, "real queue totals alone predicted an ETA")
    release.signal()
    let estimate = estimator.observe(copyingSnapshot(files: 2), uptime: 102)
    require(estimate?.bytesPerSecond == Double(bytes.count) && estimate?.remaining == 6,
            "real NAS queue progress could not produce a supported ETA")
    release.signal()
    waitFor { observed?.state == .completed }
    require(observed?.completionRecord != nil && observed?.progressFraction == 1 &&
            estimator.observe(observed!, uptime: 110) == nil, "completed tree retained its ETA or lost its receipt")
    for name in names {
        let received = try Data(contentsOf: target.appendingPathComponent(name))
        require(received == bytes, "ETA fixture output bytes changed")
    }
    print("PASS real NAS queue callbacks feed a tree ETA on APFS, then clear it after verified receipt")
}
do {
    // Exercise the production non-exclusive-rename adapter on an owned local
    // filesystem. This is a callback/counter regression, not live SMB evidence.
    let nasSource = root.appendingPathComponent("CounterSource")
    try FileManager.default.createDirectory(at: nasSource.appendingPathComponent("EmptyFolder"), withIntermediateDirectories: true)
    let payload = Data(repeating: 71, count: 2 * 1024 * 1024)
    try payload.write(to: nasSource.appendingPathComponent("Payload.bin"))
    try Data().write(to: nasSource.appendingPathComponent("Zero.bin"))
    let target = root.appendingPathComponent("CounterDestination")
    let staging = try NASExclusiveCopy.create(source: nasSource, target: target, journalParent: root)
    var copied: Int64 = 0
    var counts: [(Int, Int)] = []
    let paused = try NASExclusiveCopy.resume(staging, control: { copied >= 1024 * 1024 ? .pause : .proceed },
        progress: { copied = $0 }, fileProgress: { counts.append(($0, $1)) })
    require(paused == .paused, "NAS counter fixture did not pause")
    let resumed = try NASExclusiveCopy.resume(staging, fileProgress: { counts.append(($0, $1)) })
    require(resumed == .completed && counts.last?.0 == 2 && counts.allSatisfy { $0.1 == 2 && $0.0 <= 2 }, "NAS counter resume/zero-file mismatch")
    require(zip(counts, counts.dropFirst()).allSatisfy { $0.0.0 <= $0.1.0 }, "NAS counters regressed or double counted")
    let received = try Data(contentsOf: target.appendingPathComponent("Payload.bin"))
    require(received == payload, "NAS counter callback changed bytes")
    let replay = try NASExclusiveCopy.resume(staging, fileProgress: { counts.append(($0, $1)) })
    require(replay == .completed, "completed NAS replay failed")
    require(counts.last?.0 == 2, "completed NAS replay lost counters")
    print("PASS NAS adapter file counts across pause/resume/replay including zero-byte file and empty directory (local fixture)")

    let directory = root.appendingPathComponent("receipt-progress-queue")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    var job = DurableTransferQueue.Job(source: nasSource.path, destination: target.path)
    job.state = .paused; job.engine = "nas-exclusive"; job.staging = staging.path
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode([job]))
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": encoded])
        .write(to: directory.appendingPathComponent("copy-jobs-v1.json"))
    let continueVerification = DispatchSemaphore(value: 0)
    let queue = DurableTransferQueue(directory: directory, activityCheckpoint: { _, activity in
        if activity.checksReceipt && activity.done == 0 {
            require(continueVerification.wait(timeout: .now() + 20) == .success, "NAS queue never exposed receipt progress")
        }
    })
    var observed: [DurableTransferQueue.Job] = []
    queue.changed = { current, _, error in require(error == nil, "NAS receipt store failed"); observed = current }
    queue.refresh(); waitFor({ observed.count == 1 })
    queue.control(job.id, .proceed)
    waitFor({ observed.first?.statusKey == "transfer_phase_verifying_receipt" })
    require(observed[0].id == job.id && observed[0].state == .running &&
            observed[0].checkedBytes == 0 && observed[0].checkingTotal == 4 &&
            observed[0].checkingEntries == true && observed[0].completionRecord == nil &&
            observed[0].progressFraction < 1, "NAS queue published false completion or incorrect receipt progress")
    queue.control(job.id, .pause)
    waitFor({ observed.first?.requestedControl == "pause" })
    continueVerification.signal()
    waitFor({ observed.first?.state == .paused || observed.first?.state == .completed })
    require(observed[0].state == .paused && observed[0].completionRecord == nil &&
            observed[0].staging == staging.path, "Pause during NAS receipt verification reported completion or dropped the journal")
    queue.changed = nil
    let reopened = DurableTransferQueue(directory: directory)
    observed = []
    reopened.changed = { current, _, error in require(error == nil, "NAS receipt reopen failed"); observed = current }
    reopened.refresh()
    waitFor({ observed.first?.state == .paused })
    reopened.control(job.id, .proceed)
    waitFor({ observed.first?.state == .completed })
    require(observed[0].id == job.id, "NAS receipt resume replaced the original queue job")
    require(observed[0].completionRecord != nil && observed[0].progressFraction == 1, "NAS queue failed to publish the verified receipt")
    let published = try Data(contentsOf: target.appendingPathComponent("Payload.bin"))
    require(published == payload, "NAS queue receipt replay changed copied data")
    print("PASS NAS queue exposes independent Undo receipt progress before publishing completion and honors Pause with exact cold Resume")
}
var guarded = DurableTransferQueue.Job(source: "/a/source", destination: "/b/photo (2).jpg", move: false)
guarded.state = .running
require(DurableTransferQueue.pathConflicts(requested: "/a", writing: true, job: guarded), "parent removal can invalidate active read")
require(!DurableTransferQueue.pathConflicts(requested: "/a/source", writing: false, job: guarded), "independent reader blocked")
require(DurableTransferQueue.pathConflicts(requested: "/b/photo.jpg", writing: true, job: guarded), "pending name-family collision missed")
require(DurableTransferQueue.pathConflicts(requested: "/B/PHOTO.JPG", writing: true, job: guarded), "case-equivalent request escaped transfer reservation")
require(!DurableTransferQueue.pathConflicts(requested: "/c/other", writing: true, job: guarded), "unrelated mutation blocked")
guarded.move = true
require(DurableTransferQueue.pathConflicts(requested: "/a/source", writing: false, job: guarded), "reader can race phased move")
guarded.state = .paused
require(DurableTransferQueue.pathConflicts(requested: "/a", writing: true, job: guarded), "paused source can be removed before resume")
print("PASS mutation path guards, parent/child and pending-name families, compatible readers and paused reservations")
guarded.state = .failed
guarded.mayHaveStarted = true
guarded.staging = "/b/.OpenCommanderJob-fixture"
require(DurableTransferQueue.pathConflicts(requested: "/a", writing: true, job: guarded), "failed move lost the source reservation")
require(DurableTransferQueue.pathConflicts(requested: "/b/photo (2).jpg", writing: true, job: guarded), "failed move lost the target reservation")
require(!DurableTransferQueue.pathConflicts(requested: "/c/other", writing: true, job: guarded), "failed move blocked an unrelated mutation")
guarded.state = .paused
guarded.mayHaveStarted = false
guarded.staging = nil
require(!DurableTransferQueue.pathConflicts(requested: "/a", writing: true, job: guarded), "never-started paused move owns no reservation")
print("PASS foreground mutations honor failed-job recovery reservations and ignore never-started pauses")
require(jobs.first(where: { $0.id == id })?.canForget == false, "new completion removable before host History acknowledgement")
queue.forget(id); queue.refresh()
waitFor({ jobs.count == 3 })
queue.acknowledgeHistory(id)
waitFor({ jobs.first(where: { $0.id == id })?.historyCommitted == true })
queue.forget(id)
waitFor({ jobs.count == 2 })
require(FileManager.default.fileExists(atPath: recovered[0].destination), "forget removed copied data")
print("PASS remove completed card without deleting output or recovery data")

do {
    let clockLock = NSLock()
    var now: TimeInterval = 100
    let workerEntered = DispatchSemaphore(value: 0), releaseWorker = DispatchSemaphore(value: 0)
    var firstControl = true
    let directory = root.appendingPathComponent("monotonic-local")
    let timing = DurableTransferQueue(directory: directory, controlCheckpoint: { _ in
        guard firstControl else { return }
        firstControl = false
        workerEntered.signal()
        _ = releaseWorker.wait(timeout: .now() + 10)
    }, uptime: {
        clockLock.lock(); defer { clockLock.unlock() }
        return now
    })
    var shown: [DurableTransferQueue.Job] = []
    timing.changed = { jobs, _, error in require(error == nil, "timing queue failed"); shown = jobs }
    let target = root.appendingPathComponent("monotonic-output")
    timing.enqueue(source: source, destination: target)
    waitFor({ shown.first?.state == .running })
    require(workerEntered.wait(timeout: .now() + 5) == .success, "local timing worker did not start")
    require(shown.first?.activeWorkerUptime == 100, "running card didn't receive its actual worker start")
    clockLock.lock(); now = 143; clockLock.unlock()
    timing.compact(shown[0].id)
    waitFor({ shown.first?.compact == false })
    let savedURL = directory.appendingPathComponent("copy-jobs-v1.json")
    let checkpoint = try JSONSerialization.jsonObject(with: Data(contentsOf: savedURL)) as! [String: Any]
    let active = (checkpoint["jobs"] as! [[String: Any]])[0]
    require(active["activeElapsedCheckpoint"] as? Double == 43 && active["activeWorkerUptime"] == nil,
        "saved local worker interval was not monotonic or leaked its boot-relative start")
    releaseWorker.signal()
    waitFor({ shown.first?.state == .completed })
    require(shown.first?.elapsed == 43 && shown.first?.activeWorkerUptime == nil,
        "local completion didn't settle the same monotonic interval")
    let copied = try Data(contentsOf: target)
    require(copied == bytes, "timing regression didn't produce exact local bytes")

    let legacy = root.appendingPathComponent("legacy-local-time")
    try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: false)
    let older = active.filter { $0.key != "activeElapsedCheckpoint" }.merging([
        "elapsed": 7, "activeSince": 100, "lastActivity": 111
    ]) { _, fixtureValue in fixtureValue }
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 2, "jobs": [older]])
        .write(to: legacy.appendingPathComponent("copy-jobs-v1.json"))
    let legacyQueue = DurableTransferQueue(directory: legacy)
    var restored: DurableTransferQueue.Job?
    legacyQueue.changed = { jobs, _, error in require(error == nil, "legacy clock journal rejected"); restored = jobs.first }
    legacyQueue.refresh()
    waitFor({ restored?.state == .paused })
    require(restored?.elapsed == 18, "legacy queue duration was lost")
    print("PASS live local monotonic duration, persisted interval, exact completion and legacy elapsed recovery")
}

// Simulate a process exit after engine publication but before the queue index
// was updated. Reopening must never start work until explicitly resumed.
let storeURL = store.appendingPathComponent("copy-jobs-v1.json")
var stored = try JSONSerialization.jsonObject(with: Data(contentsOf: storeURL)) as! [String: Any]
var savedJobs = stored["jobs"] as! [[String: Any]]
let restartID = UUID(uuidString: savedJobs[0]["id"] as! String)!
savedJobs[0]["state"] = "running"
savedJobs[0]["requestedControl"] = "pause"
savedJobs[0]["workPhase"] = "verifying"
savedJobs[0]["checkedBytes"] = 8
savedJobs[0]["checkingTotal"] = 12
savedJobs[0]["error"] = "synthetic previous error"
savedJobs[0]["elapsed"] = 17
savedJobs[0]["activeSince"] = 100
savedJobs[0]["lastActivity"] = 90_000
savedJobs[0]["activeElapsedCheckpoint"] = 11
savedJobs[0]["plannedFiles"] = 10
stored["jobs"] = savedJobs
try JSONSerialization.data(withJSONObject: stored).write(to: storeURL)
let restart = DurableTransferQueue(directory: store)
var restartJobs: [DurableTransferQueue.Job] = []
restart.changed = { snapshot, _, error in require(error == nil, "restart failed"); restartJobs = snapshot }
restart.refresh()
waitFor({ restartJobs.first(where: { $0.id == restartID })?.state == .paused })
RunLoop.current.run(until: Date().addingTimeInterval(0.2))
require(restartJobs.first(where: { $0.id == restartID })?.state == .paused, "recovered job started automatically")
let stopped = restartJobs.first { $0.id == restartID }!
require(stopped.elapsed == 28 && stopped.activeElapsedCheckpoint == nil && stopped.activeWorkerUptime == nil &&
        stopped.plannedFiles == nil,
    "cold recovery followed the wall clock or carried the old worker's time into the next run")
require(stopped.requestedControl == nil && stopped.workPhase == nil && stopped.checkingTotal == nil,
    "restart kept a dead worker's pending request/verification phase")
restart.setForegroundOperationActive(true)
restart.control(restartID, .proceed)
waitFor({ restartJobs.first(where: { $0.id == restartID })?.state == .queued })
RunLoop.current.run(until: Date().addingTimeInterval(0.2))
require(restartJobs.first(where: { $0.id == restartID })?.state == .queued, "resume started underneath a foreground action")
restart.setForegroundOperationActive(false)
waitFor({ restartJobs.first(where: { $0.id == restartID })?.state == .completed })
require(restartJobs.first(where: { $0.id == restartID })?.error == "synthetic previous error", "successful resume silently discarded previous failure")
let completedRestart = try DurableTransferQueue.historyOperation(restartJobs.first { $0.id == restartID }!)
switch completedRestart {
case .copy(let records):
    require(records.first?.earlierTransferFailure?.reason == .legacy && records.first?.historyErrorMessage == nil,
            "successful local History lost the earlier error or exposed it as current")
case .cloud(let record):
    require(record.earlierTransferFailure?.reason == .legacy && record.failureMessage == nil,
            "legacy queue History lost the earlier error or exposed it as current")
default: fatalError("unexpected local retry history operation")
}
print("PASS restart recovers a running index as paused, explicit resume validates completed publication")
let gateQueue = DurableTransferQueue(directory: root.appendingPathComponent("foreground-gate"))
var gateJobs: [DurableTransferQueue.Job] = []
gateQueue.changed = { snapshot, _, error in require(error == nil, "foreground gate failed"); gateJobs = snapshot }
gateQueue.setForegroundOperationActive(true)
let gatedDestination = root.appendingPathComponent("foreground-result")
gateQueue.enqueue(source: source, destination: gatedDestination)
waitFor({ gateJobs.count == 1 })
RunLoop.current.run(until: Date().addingTimeInterval(0.2))
require(gateJobs[0].state == .queued && !FileManager.default.fileExists(atPath: gatedDestination.path), "new job escaped foreground gate")
gateQueue.setForegroundOperationActive(false)
waitFor({ gateJobs[0].state == .completed })
let gatedBytes = try Data(contentsOf: gatedDestination)
require(gatedBytes == bytes, "released foreground gate copy differs")
print("PASS foreground mutation gate defers new/resumed jobs until release without losing queued work")

do {
    let scopeRoot = root.appendingPathComponent("cloud-independent-deletion")
    let input = scopeRoot.appendingPathComponent("Protected")
    let output = scopeRoot.appendingPathComponent("Target")
    let independent = scopeRoot.appendingPathComponent("Independent")
    for directory in [input, output, independent] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    let protectedSource = input.appendingPathComponent("Source.txt")
    let protectedTarget = output.appendingPathComponent("Old.txt")
    let victim = independent.appendingPathComponent("Victim.txt")
    let proof = Data("immutable cloud reservation proof\n".utf8)
    for file in [protectedSource, protectedTarget, victim] { try proof.write(to: file) }
    let scope = CommanderLocalReservation(reading: [protectedSource], writing: [output])
    require(scope.isValid && !scope.conflicts(reading: [protectedSource]), "read/read reservation conflict")
    require(scope.conflicts(writing: [protectedSource]) && scope.conflicts(writing: [input]), "source/ancestor not reserved")
    require(scope.conflicts(reading: [protectedTarget]) && scope.conflicts(writing: [protectedTarget]), "destination subtree not reserved")
    require(!scope.conflicts(writing: [victim]), "independent file falsely reserved")
    let alias = scopeRoot.appendingPathComponent("Link")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: input)
    require(scope.conflicts(writing: [alias.appendingPathComponent("Source.txt")]), "symlink-parent alias escaped reservation")
    let temporaryAlias = URL(fileURLWithPath: protectedSource.path.replacingOccurrences(of: "/private/tmp/", with: "/tmp/"))
    require(scope.conflicts(writing: [temporaryAlias]), "macOS temporary alias escaped reservation")
    require(scope.conflicts(writing: [input.appendingPathComponent("Source (2).txt")]), "conflict-name family escaped reservation")
    require(scope.conflicts(writing: [URL(fileURLWithPath: protectedSource.path.uppercased())]), "case alias escaped reservation")
    let unicodeScope = CommanderLocalReservation(writing: [input.appendingPathComponent("Prüfung.txt")])
    require(unicodeScope.conflicts(writing: [input.appendingPathComponent("PRU\u{308}FUNG.txt")]), "Unicode/case alias escaped reservation")
    let invalid = CommanderLocalReservation(reading: [URL(string: "https://example.invalid/")!])
    require(!invalid.isValid && invalid.conflicts(writing: [victim]), "non-file reservation did not fail closed")
    print("PASS immutable read/write reservation: source/destination/ancestor/name-family, macOS and symlink-parent aliases; malformed intent fails closed")

    let scopedQueue = DurableTransferQueue(directory: scopeRoot.appendingPathComponent("Queue"))
    var scopedJobs: [DurableTransferQueue.Job] = []
    scopedQueue.changed = { snapshot, _, error in require(error == nil, "scoped foreground store failed"); scopedJobs = snapshot }
    scopedQueue.setForegroundOperationActive(true, independentDeletions: scope)
    scopedQueue.enqueueDeletion(source: protectedSource, toTrash: false)
    scopedQueue.enqueueDeletion(source: protectedTarget, toTrash: false)
    scopedQueue.enqueueDeletion(source: victim, toTrash: false)
    let independentCopy = independent.appendingPathComponent("FutureCopy.txt")
    scopedQueue.enqueue(source: source, destination: independentCopy)
    waitFor { scopedJobs.count == 4 && scopedJobs.contains { $0.source == victim.path && $0.state == .completed } }
    for file in [protectedSource, protectedTarget] {
        require(scopedJobs.first { $0.source == file.path }?.state == .queued, "protected deletion ran during cloud transfer")
        require(scopedJobs.first { $0.source == file.path }?.waitingForReservedPaths == true, "protected deletion lacks visible reservation reason")
        let actual = try Data(contentsOf: file)
        require(actual == proof, "cloud original/target changed")
    }
    require(!FileManager.default.fileExists(atPath: victim.path), "independent deletion did not run")
    require(!FileManager.default.fileExists(atPath: independentCopy.path), "unreserved copy escaped foreground mutation gate")
    let completedDelete = scopedJobs.first { $0.source == victim.path }!
    let recovery = try Data(contentsOf: URL(fileURLWithPath: completedDelete.destination))
    require(recovery == proof, "independent delete lacks exact recovery payload")
    let sourceDelete = scopedJobs.first { $0.source == protectedSource.path }!.id
    let targetDelete = scopedJobs.first { $0.source == protectedTarget.path }!.id
    scopedQueue.control(sourceDelete, .cancel)
    scopedQueue.control(targetDelete, .pause)
    waitFor { scopedJobs.first { $0.id == sourceDelete }?.state == .cancelled && scopedJobs.first { $0.id == targetDelete }?.state == .paused }
    scopedQueue.setForegroundOperationActive(false)
    waitFor { scopedJobs.first { $0.destination == independentCopy.path }?.state == .completed }
    require(scopedJobs.first { $0.id == targetDelete }?.state == .paused, "foreground release resumed another paused deletion")
    let finalSource = try Data(contentsOf: protectedSource), finalTarget = try Data(contentsOf: protectedTarget)
    require(finalSource == proof && finalTarget == proof, "blocked/cancelled/paused originals changed")
    let finalCopy = try Data(contentsOf: independentCopy)
    require(finalCopy == bytes, "released unrelated copy differs")
    scopedQueue.control(targetDelete, .proceed)
    waitFor { scopedJobs.first { $0.id == targetDelete }?.state == .completed }
    require(!FileManager.default.fileExists(atPath: protectedTarget.path), "explicit resumed deletion did not finish")
    print("PASS scoped foreground cloud transfer: independent durable deletion completes with recovery; protected source/target wait visibly; other copies remain gated; cancel/pause/release/resume preserve identities and bytes")
}

let bulkQueue = DurableTransferQueue(directory: root.appendingPathComponent("bulk-controls"))
var bulkJobs: [DurableTransferQueue.Job] = []
var bulkMaximumRunning = 0
bulkQueue.changed = { snapshot, _, error in
    require(error == nil, "bulk controls store failure")
    bulkJobs = snapshot
    bulkMaximumRunning = max(bulkMaximumRunning, snapshot.filter { $0.state == .running }.count)
}
bulkQueue.setForegroundOperationActive(true)
bulkQueue.setLimit(2)
for number in 1...3 { bulkQueue.enqueue(source: source, destination: root.appendingPathComponent("bulk-\(number)")) }
waitFor({ bulkJobs.count == 3 })
bulkQueue.controlAll(.pause)
bulkQueue.setForegroundOperationActive(false)
waitFor({ bulkJobs.allSatisfy { $0.state == .paused } })
require(bulkJobs.allSatisfy { !FileManager.default.fileExists(atPath: $0.destination) }, "pause all started a queued job")
bulkQueue.controlAll(.proceed)
waitFor({ bulkJobs.allSatisfy { $0.state == .completed } })
require(bulkMaximumRunning <= 2, "resume all exceeded concurrency")
for job in bulkJobs {
    let copied = try Data(contentsOf: URL(fileURLWithPath: job.destination))
    require(copied == bytes, "bulk resume changed bytes")
}
print("PASS atomic pause-all/resume-all preserves queued work, byte integrity and concurrency")
let reservedDirectory = root.appendingPathComponent("paused-reservation")
let pausedID = try savePausedCopy(from: source, to: root.appendingPathComponent("reserved-copy"), in: reservedDirectory)
let reservedQueue = DurableTransferQueue(directory: reservedDirectory)
var reservedJobs: [DurableTransferQueue.Job] = []
reservedQueue.changed = { snapshot, _, error in require(error == nil, "reservation store failed"); reservedJobs = snapshot }
reservedQueue.refresh()
waitFor({ reservedJobs.count == 1 && reservedJobs[0].state == .paused })
reservedQueue.enqueue(source: source, destination: root.appendingPathComponent("reserved-move"), move: true)
waitFor({ reservedJobs.count == 2 && reservedJobs[0].state == .paused && reservedJobs[1].state == .queued })
RunLoop.current.run(until: Date().addingTimeInterval(0.2))
require(reservedJobs[1].state == .queued && FileManager.default.fileExists(atPath: source.path), "move invalidated paused copy source")
reservedQueue.control(pausedID, .cancel)
waitFor({ reservedJobs[1].state == .completed })
require(reservedJobs[0].state == .cancelled, "cancel restarted paused work")
print("PASS paused source blocks later conflicting move; cancel releases reservation without starting paused jobs")

func testRemoveCompletedCards() throws {
    let directory = root.appendingPathComponent("remove-completed")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    let source = directory.appendingPathComponent("cleanup-source")
    try bytes.write(to: source)
    let recovery = directory.appendingPathComponent("recovery.txt")
    let preserved = Data("preserve recovery".utf8)
    try preserved.write(to: recovery)
    let states: [DurableTransferQueue.State] = [.completed, .completed, .cancelled, .cancelled, .paused, .failed, .queued, .running]
    let seeded = states.enumerated().map { index, state in
        var job = DurableTransferQueue.Job(source: source.path, destination: directory.appendingPathComponent("target-\(index)").path)
        job.state = state
        job.historyCommitted = state == .completed ? true : nil // These fixtures represent already committed History.
        if index == 1 || index == 3 { job.engine = "nas-exclusive" }
        job.backup = recovery.path
        return job
    }
    let data = try JSONEncoder().encode(seeded)
    for job in seeded.prefix(2) { try bytes.write(to: URL(fileURLWithPath: job.destination)) }
    let encodedJobs = try JSONSerialization.jsonObject(with: data)
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": encodedJobs])
        .write(to: directory.appendingPathComponent("copy-jobs-v1.json"), options: .atomic)
    let cleanup = DurableTransferQueue(directory: directory)
    var observed: [DurableTransferQueue.Job] = []
    cleanup.changed = { snapshot, _, error in require(error == nil, "bulk removal persistence failed"); observed = snapshot }
    cleanup.refresh(); waitFor({ observed.count == 8 })
    var tracker = cleanup.initialFailureTracker
    require(observed.contains { $0.state == .failed }, "startup lost failed card")
    require(tracker.observe(observed) == nil, "old failure replaced startup location status")
    var next = observed
    let index = next.firstIndex { $0.state == .paused }!
    next[index].state = .failed
    var firstCallback = cleanup.initialFailureTracker
    require(firstCallback.observe(next)?.id == next[index].id, "fresh failure in first callback hidden")
    require(tracker.observe(next)?.id == next[index].id, "new failure hidden")
    require(tracker.observe(next) == nil, "failure announced twice")
    next[index].state = .running
    require(tracker.observe(next) == nil, "retry announced failure")
    next[index].state = .failed
    require(tracker.observe(next)?.id == next[index].id, "failed retry hidden")
    print("PASS startup keeps historical failures in queue without replacing location status and reports new failures and retries")
    let before = observed
    cleanup.forgetCompleted(); waitFor({ observed.count == 6 })
    require(observed.allSatisfy { $0.state != .completed }, "completed cards remain")
    require(Set(observed.map(\.id)) == Set(seeded.dropFirst(2).map(\.id)), "bulk removal lost unfinished or cancelled jobs")
    require(DurableTransferQueue.shouldRefreshPanes(previous: before, current: observed), "removed cards did not request pane refresh")
    require(!DurableTransferQueue.shouldRefreshPanes(previous: observed, current: observed), "unchanged progress requested redundant pane refresh")
    cleanup.forget(seeded[3].id); cleanup.refresh()
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    require(observed.contains { $0.id == seeded[3].id }, "NAS partial recovery card removed")
    let persisted = DurableTransferQueue(directory: directory)
    var reopened: [DurableTransferQueue.Job] = []
    persisted.changed = { snapshot, _, error in require(error == nil, "reopen removal failed"); reopened = snapshot }
    persisted.refresh(); waitFor({ reopened.count == 6 })
    require(Set(reopened.map(\.id)) == Set(observed.map(\.id)), "removed cards reappeared after restart")
    let sourceData = try Data(contentsOf: source)
    let recoveryData = try Data(contentsOf: recovery)
    require(sourceData == bytes && recoveryData == preserved, "card removal deleted source or recovery contents")
    for job in seeded.prefix(2) {
        let copied = try Data(contentsOf: URL(fileURLWithPath: job.destination))
        require(copied == bytes, "card removal deleted completed target file")
    }

    let emptyDirectory = root.appendingPathComponent("remove-last-completed")
    try FileManager.default.createDirectory(at: emptyDirectory, withIntermediateDirectories: false)
    let completedJobs = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Array(seeded.prefix(2))))
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": completedJobs])
        .write(to: emptyDirectory.appendingPathComponent("copy-jobs-v1.json"), options: .atomic)
    let emptyQueue = DurableTransferQueue(directory: emptyDirectory)
    var emptySnapshot: [DurableTransferQueue.Job] = seeded
    emptyQueue.changed = { snapshot, _, error in require(error == nil, "empty removal failed"); emptySnapshot = snapshot }
    emptyQueue.refresh(); waitFor({ emptySnapshot.count == 2 })
    let lastCards = emptySnapshot
    emptyQueue.forgetCompleted(); waitFor({ emptySnapshot.isEmpty })
    require(DurableTransferQueue.shouldRefreshPanes(previous: lastCards, current: emptySnapshot), "removing last cards did not refresh panes")
    var cancelling = seeded[3]
    cancelling.state = .running
    cancelling.nasCancelPending = true
    var retained = cancelling
    retained.state = .cancelled
    retained.nasCancelPending = false
    var removed = retained
    removed.filePayloadDiscarded = true
    require(!DurableTransferQueue.shouldRefreshPanes(previous: [cancelling], current: [retained]),
            "unremoved partial requested pane refresh")
    require(DurableTransferQueue.shouldRefreshPanes(previous: [cancelling], current: [removed]),
            "completed NAS cancellation did not refresh the partial destination")
    require(!DurableTransferQueue.shouldRefreshPanes(previous: [removed], current: [removed]),
            "completed NAS cancellation requested another refresh")
    print("PASS NAS cancellation refreshes once when its public partial has been discarded")
    print("PASS remove all completed: mixed-state protection, NAS recovery, persistence, last-card refresh and preserved files")
}
try testRemoveCompletedCards()

func testQueueAdmissionErrors() throws {
    let source = root.appendingPathComponent("admission-source")
    try bytes.write(to: source)
    let invalidRoot = root.appendingPathComponent("invalid-queue")
    try FileManager.default.createDirectory(at: invalidRoot, withIntermediateDirectories: false)
    let journal = invalidRoot.appendingPathComponent("copy-jobs-v1.json")
    let damaged = Data("{ synthetic damaged journal".utf8)
    try damaged.write(to: journal)
    let invalid = DurableTransferQueue(directory: invalidRoot)
    var errorKey: String?
    var snapshot: [DurableTransferQueue.Job] = []
    invalid.changed = { jobs, _, error in snapshot = jobs; errorKey = error }
    invalid.enqueue(source: source, destination: root.appendingPathComponent("never-published"))
    waitFor { errorKey != nil }
    require(errorKey == "transfer_store_error" && snapshot.isEmpty, "damaged queue error must be stable, not accepted or raw decoder text")
    let retainedJournal = try Data(contentsOf: journal)
    require(retainedJournal == damaged, "damaged journal silently replaced")
    require(!FileManager.default.fileExists(atPath: root.appendingPathComponent("never-published").path), "damaged queue wrote destination")

    let fullRoot = root.appendingPathComponent("full-queue")
    try FileManager.default.createDirectory(at: fullRoot, withIntermediateDirectories: false)
    let seeded = (0..<1000).map { index in
        DurableTransferQueue.Job(source: source.path, destination: root.appendingPathComponent("old-\(index)").path, state: .cancelled)
    }
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(seeded))
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 2, "jobs": encoded]).write(to: fullRoot.appendingPathComponent("copy-jobs-v1.json"))
    let full = DurableTransferQueue(directory: fullRoot)
    var fullError: String?
    var fullJobs: [DurableTransferQueue.Job] = []
    full.changed = { jobs, _, error in fullJobs = jobs; fullError = error }
    full.enqueue(source: source, destination: root.appendingPathComponent("after-full"))
    waitFor { fullError != nil }
    require(fullError == "transfer_queue_full" && fullJobs.count == 1000, "full queue mislabeled as corrupt or silently admitted")
    full.forget(seeded[0].id)
    waitFor { fullJobs.count == 999 && fullError == nil }
    full.enqueue(source: source, destination: root.appendingPathComponent("after-full"))
    waitFor { fullJobs.contains { $0.destination.hasSuffix("/after-full") && $0.state == .completed } }
    let retriedBytes = try Data(contentsOf: root.appendingPathComponent("after-full"))
    require(retriedBytes == bytes, "queue did not recover after freeing a card")
    print("PASS damaged/full queue admission: localized error keys, no silent data loss, safe refusal and retry after card removal")
}
try testQueueAdmissionErrors()

do {
    let tree = root.appendingPathComponent("smb-relocation-proofs")
    try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: false)
    let child = tree.appendingPathComponent("Prüfung.txt")
    try Data("original".utf8).write(to: child)
    let original = try SafeFileOperations.smbDeletionSnapshots(tree, comparison: .relocation)
    let date = Date(timeIntervalSince1970: 1_000_000)
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: child.path)
    let relocated = try SafeFileOperations.smbDeletionSnapshots(tree, comparison: .relocation)
    require(original.portable != relocated.portable && original.comparison == relocated.comparison,
            "SMB relocation proof should tolerate only the regular child modification date")
    let inode = try SafeFileOperations.smbDeletionSnapshots(tree, comparison: .recoveryInode)
    let exact = try SafeFileOperations.snapshot(tree)
    require(inode.portable == relocated.portable && inode.comparison == exact, "Undo did not keep exact staged identity")
    try Data("replaced".utf8).write(to: child)
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: child.path)
    let altered = try SafeFileOperations.smbDeletionSnapshots(tree, comparison: .relocation)
    require(altered.comparison != relocated.comparison, "relocation proof accepted changed bytes with identical timestamps")
    print("PASS SMB relocation reconciles child timestamps while sealing exact bytes and staged Undo identity")
}
let pageJobs = (0..<1000).map { DurableTransferQueue.Job(source: "/source/\($0)", destination: "/target/\($0)") }
let pages = (0..<20).map { DurableTransferQueue.cardPage(pageJobs, index: $0) }
require(pages.allSatisfy { $0.jobs.count == 50 && $0.count == 20 }, "unbounded transfer card page")
require(pages.flatMap(\.jobs).map(\.id) == pageJobs.reversed().map(\.id), "paged cards lost, duplicated or reordered jobs")
require(DurableTransferQueue.cardPage(pageJobs, index: -100).index == 0, "negative page not clamped")
require(DurableTransferQueue.cardPage(pageJobs, index: 100).index == 19, "high page not clamped")
require(DurableTransferQueue.cardPage(Array(pageJobs.prefix(3)), index: 19).index == 0, "removal did not clamp current page")
require(DurableTransferQueue.cardPage([], index: 2).jobs.isEmpty, "empty queue invented cards")
print("PASS 1,000 transfer cards: bounded pages, complete newest-first coverage and page clamping after removal")
