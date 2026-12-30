import Foundation
import Darwin

let fm = FileManager.default
guard (2...3).contains(CommandLine.arguments.count) else { fatalError("Pass the isolated mounted fixture") }
let volume = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
if CommandLine.arguments.last == "--smb-native-completion" {
    guard volume.pathComponents.count == 4, volume.pathComponents[1] == "Volumes",
          volume.lastPathComponent.hasPrefix("OpenCommander-QA-DistinctRename-"),
          NASExclusiveCopy.isSMB(volume) else { fatalError("Pass the owned SMB fixture") }
    let fixture = volume.appendingPathComponent("Completion-" + UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: fixture, withIntermediateDirectories: false)
    let local = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
        .appendingPathComponent("OpenCommander-SMBCompletion-" + UUID().uuidString)
    try fm.createDirectory(at: local, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let source = local.appendingPathComponent("Source.txt")
    let target = fixture.appendingPathComponent("Source.txt")
    let data = Data("owned SMB file for completion verification\n".utf8)
    try data.write(to: source, options: .withoutOverwriting)
    let queue = DurableTransferQueue(directory: local.appendingPathComponent("queue"))
    var terminal: DurableTransferQueue.Job?
    queue.changed = { jobs, _, error in
        precondition(error == nil)
        terminal = jobs.first { [.completed, .failed, .cancelled].contains($0.state) }
    }
    queue.enqueue(source: source, destination: target, selectedSource: try SelectedFileIdentity(at: source))
    let deadline = DispatchTime.now() + 30
    while terminal == nil && DispatchTime.now() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    guard let job = terminal, job.state == .completed, job.engine == "nas-exclusive",
          job.completionRecord != nil, job.smbTargetMount != nil else {
        fatalError("SMB copy did not complete: \(terminal?.errorMessage ?? "no result")")
    }
    let copied = try Data(contentsOf: target)
    precondition(copied == data)
    precondition(job.externalSynchronizationUnverified != true, "Confirmed SMB publication still warns about sync")
    try fm.removeItem(at: fixture)
    try fm.removeItem(at: local)
    print("PASS durable native SMB copy receipt and byte readback without a writeback warning")
    exit(0)
}
if CommandLine.arguments.last == "--smb-batch-rename" {
    guard volume.pathComponents.count == 4, volume.pathComponents[1] == "Volumes",
          volume.lastPathComponent.hasPrefix("OpenCommander-QA-DistinctRename-"),
          NASExclusiveCopy.isSMB(volume) else { fatalError("Pass the owned SMB rename fixture") }
    let fixture = volume.appendingPathComponent("Batch-" + UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: fixture, withIntermediateDirectories: false)
    let journalRoot = fm.temporaryDirectory.appendingPathComponent("OpenCommander-SMBRename-" + UUID().uuidString)
    let original = fixture.appendingPathComponent("Prüfung.txt")
    let originalFolder = fixture.appendingPathComponent("Ordner", isDirectory: true)
    let changed = fixture.appendingPathComponent("日本語.txt")
    let changedFolder = fixture.appendingPathComponent("Archiv", isDirectory: true)
    let content = Data("owned SMB file\n".utf8)
    let child = Data("owned SMB directory child\n".utf8)
    try content.write(to: original, options: .withoutOverwriting)
    try fm.createDirectory(at: originalFolder, withIntermediateDirectories: false)
    try child.write(to: originalFolder.appendingPathComponent("Kind.txt"), options: .withoutOverwriting)

    func rows() throws -> [CommanderTools.Rename] {
        try [(original, changed), (originalFolder, changedFolder)].map { source, destination in
            .init(source: source, destination: destination, identity: try CommanderTools.identity(source))
        }
    }
    let journal = try CommanderRenameJournal(root: journalRoot)
    _ = try CommanderTools.rename(rows(), cancel: FileOperationCancellation(), journal: journal)
    precondition(!fm.fileExists(atPath: original.path) && !fm.fileExists(atPath: originalFolder.path))
    let copiedFile = try Data(contentsOf: changed)
    let copiedChild = try Data(contentsOf: changedFolder.appendingPathComponent("Kind.txt"))
    precondition(copiedFile == content && copiedChild == child)
    let reopened = try CommanderRenameJournal(root: journalRoot, id: journal.id)
    let recovered = try reopened.recover()
    precondition(recovered.count == 2 && recovered.allSatisfy(\.hasExclusiveRenameStage))
    for record in recovered.reversed() {
        try record.undo(move: true, didRestore: { try reopened.finish(record) })
    }
    let restoredFile = try Data(contentsOf: original)
    let restoredChild = try Data(contentsOf: originalFolder.appendingPathComponent("Kind.txt"))
    precondition(restoredFile == content && restoredChild == child)
    precondition(!fm.fileExists(atPath: changed.path) && !fm.fileExists(atPath: changedFolder.path))
    let afterUndo = try reopened.recover()
    precondition(afterUndo.isEmpty)

    let collision = try CommanderRenameJournal(root: journalRoot)
    let occupied = Data("late independent SMB target\n".utf8)
    var introducedCollision = false
    do {
        _ = try CommanderTools.rename(rows(), cancel: FileOperationCancellation(), journal: collision, checkpoint: { count in
            if count == 1 {
                try occupied.write(to: changedFolder, options: .withoutOverwriting)
                introducedCollision = true
            }
        })
        fatalError("Late SMB rename collision was accepted")
    } catch {
        let sourceBytes = try Data(contentsOf: original)
        let targetBytes = try Data(contentsOf: changedFolder)
        let untouchedChild = try Data(contentsOf: originalFolder.appendingPathComponent("Kind.txt"))
        precondition(introducedCollision && sourceBytes == content && targetBytes == occupied && untouchedChild == child)
        precondition(!fm.fileExists(atPath: changed.path))
    }
    try fm.removeItem(at: fixture)
    try fm.removeItem(at: journalRoot)
    print("PASS SMB batch rename, reopened Undo and late conflict rollback preserve exact file and folder contents")
    exit(0)
}
guard volume.path.hasPrefix("/private/tmp/OpenCommander-NTFS-Queue-"), volume.lastPathComponent == "mount" else { fatalError("Not an isolated fixture mountpoint") }
let resumeInfo = volume.deletingLastPathComponent().appendingPathComponent("resume.json")
let queueDirectory = volume.deletingLastPathComponent().appendingPathComponent("queue", isDirectory: true)

if let mode = CommandLine.arguments.last,
   ["--legacy-file-record", "--legacy-file-offline", "--legacy-file-retry", "--legacy-file-retry-interrupt"].contains(mode) {
    let fixture = volume.deletingLastPathComponent()
    let bytes = Data((0..<(1024 * 1024 + 17)).map { UInt8(truncatingIfNeeded: $0 ^ ($0 >> 13)) })
    let tree = ProcessInfo.processInfo.environment["OC_TEST_NTFS_LEGACY_TREE"] == "1"
    let move = ProcessInfo.processInfo.environment["OC_TEST_NTFS_LEGACY_MOVE"] == "1"
    let replace = ProcessInfo.processInfo.environment["OC_TEST_NTFS_LEGACY_REPLACE"] == "1"
    precondition(!(move || replace) || tree)
    let name = tree ? "Original Grüsse" : "Original Grüsse.bin"
    let source = fixture.appendingPathComponent(name)
    let target = volume.appendingPathComponent(name)
    let sourceFile = tree ? source.appendingPathComponent("日本語.bin") : source
    let targetFile = tree ? target.appendingPathComponent("日本語.bin") : target
    let empty = "Empty Unterordner"
    let previousFile = target.appendingPathComponent("previous.txt")
    let previousBytes = Data("The original target that Undo must restore.\n".utf8)
    func verifyEmptyFolder(_ root: URL) throws {
        if tree {
            let children = try fm.contentsOfDirectory(atPath: root.appendingPathComponent(empty).path)
            precondition(children.isEmpty)
        }
    }
    struct QueueSnapshot: Decodable { let jobs: [DurableTransferQueue.Job] }
    let store = queueDirectory.appendingPathComponent("copy-jobs-v1.json")
    func savedJob() throws -> DurableTransferQueue.Job {
        let snapshot = try JSONDecoder().decode(QueueSnapshot.self, from: Data(contentsOf: store))
        guard snapshot.jobs.count == 1, let job = snapshot.jobs.first,
              job.source == source.path, job.destination == target.path else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return job
    }
    func runQueue(_ queue: DurableTransferQueue, until finished: (DurableTransferQueue.Job) -> Bool) -> DurableTransferQueue.Job {
        var current: DurableTransferQueue.Job?
        queue.changed = { entries, _, error in
            precondition(error == nil && entries.count == 1)
            current = entries.first
        }
        defer { queue.changed = nil }
        let deadline = DispatchTime.now() + 30
        func awaitCurrent(_ matches: (DurableTransferQueue.Job) -> Bool) -> DurableTransferQueue.Job {
            while DispatchTime.now() < deadline {
                if let job = current, matches(job) { return job }
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            fatalError("Legacy copy retry did not reach expected state: \(current?.errorMessage ?? "missing result")")
        }
        queue.refresh()
        let initial = awaitCurrent { [.paused, .failed].contains($0.state) && $0.completionRecord == nil }
        // Capture the initial callback before waiting for retry outcomes.
        current = nil
        queue.control(initial.id, .proceed)
        return awaitCurrent(finished)
    }
    if mode == "--legacy-file-retry-interrupt" {
        var sawVerifiedTargetBeforeRetainingSource = false
        let queue = DurableTransferQueue(directory: queueDirectory, activityCheckpoint: { _, work in
            guard move, work.phase == .moving, !sawVerifiedTargetBeforeRetainingSource else { return }
            do {
                let original = try Data(contentsOf: sourceFile)
                let published = try Data(contentsOf: targetFile)
                try verifyEmptyFolder(target)
                precondition(original == bytes && published == bytes)
                sawVerifiedTargetBeforeRetainingSource = true
            } catch { fatalError("Could not verify target before source retention: \(error)") }
        }, completionCheckpoint: { _ in throw POSIXError(.EIO) })
        let stopped = runQueue(queue) { $0.state == .failed && $0.engine == "nas-exclusive" }
        precondition(stopped.completionRecord == nil && stopped.supersededNTFSCheckpoint != nil)
        if move {
            precondition(sawVerifiedTargetBeforeRetainingSource && !SafeFileOperations.exists(source))
            print("PASS old move retains the source only after byte-exact target verification")
        }
        print("PASS interrupted after publication and before the queue receipt")
        exit(0)
    }
    if mode == "--legacy-file-record" {
        if tree { try fm.createDirectory(at: source.appendingPathComponent(empty), withIntermediateDirectories: true) }
        try bytes.write(to: sourceFile, options: .withoutOverwriting)
        if replace {
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            try previousBytes.write(to: previousFile, options: .withoutOverwriting)
        }
        let old = tree ? try DurableTreeTransfer.create(source: source, destination: target, move: move, replace: replace)
            : try DurableFileCopy.create(source: source, destination: target)
        do {
            if tree { _ = try DurableTreeTransfer.resume(old) }
            else { _ = try DurableFileCopy.resume(old) }
            fatalError("Expected legacy exclusive rename to be refused")
        } catch DurableFileCopy.Failure.exclusivePublicationUnavailable {}
        if tree {
            let journal = try DurableTreeTransfer.inspect(old)
            precondition(journal.entries.count == 3 && journal.entries.contains { $0.stage != nil })
        } else {
            let journal = try DurableFileCopy.inspect(old)
            precondition(journal.offset == bytes.count && journal.state == .paused)
        }
        var saved = DurableTransferQueue.Job(source: source.path, destination: target.path)
        saved.state = .failed
        saved.engine = tree ? "tree" : "file"
        saved.move = move ? true : nil
        saved.replace = replace ? true : nil
        saved.staging = old.path
        saved.ntfsTargetMount = volume.path
        saved.bytes = Int64(bytes.count)
        saved.failure = HistoryFailure(DurableFileCopy.Failure.exclusivePublicationUnavailable)
        try fm.createDirectory(at: queueDirectory, withIntermediateDirectories: false)
        let jobs = try JSONSerialization.jsonObject(with: JSONEncoder().encode([saved]))
        try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": jobs])
            .write(to: store, options: .withoutOverwriting)
        print("PASS persisted old NTFS copy after refused exclusive rename")
        exit(0)
    }
    let saved = try savedJob()
    if mode == "--legacy-file-offline" {
        let queue = DurableTransferQueue(directory: queueDirectory)
        let paused = runQueue(queue) { $0.state == .paused && $0.needsReconnect }
        let contents = try fm.contentsOfDirectory(atPath: volume.path)
        let sourceBytes = try Data(contentsOf: sourceFile)
        precondition(paused.id == saved.id && paused.staging == saved.staging &&
                     paused.failure == nil && paused.completionRecord == nil && contents.isEmpty && sourceBytes == bytes)
        print("PASS missing NTFS mount removes the old presentation error and preserves the saved job")
        exit(0)
    }
    guard saved.failure == nil, saved.needsReconnect, let path = saved.staging else {
        fatalError("Expected persisted reconnect status before reopening the old engine")
    }
    let old = URL.nativeFileURL(path)
    let payload: URL
    if tree {
        let journal = try DurableTreeTransfer.inspect(old)
        guard let child = journal.entries.first(where: { $0.kind == FileAttributeType.typeRegular.rawValue })?.stage else {
            fatalError("Missing owned child checkpoint")
        }
        payload = URL.nativeFileURL(child).appendingPathComponent("payload")
    } else {
        payload = old.appendingPathComponent("payload")
    }
    do {
        let occupied = Data("independent destination".utf8)
        let parkedTarget = volume.appendingPathComponent("Parked original target")
        if replace {
            precondition(!SafeFileOperations.exists(parkedTarget) && rename(target.path, parkedTarget.path) == 0)
        }
        try occupied.write(to: target, options: .withoutOverwriting)
        do {
            if tree { _ = try DurableTreeTransfer.prepareLegacyRemovableTree(old, source: source, destination: target, move: move, replace: replace, check: {}) }
            else { _ = try DurableFileCopy.prepareLegacyNTFSCopy(old, source: source, destination: target, check: {}) }
            fatalError("Migrated onto an independent destination")
        } catch NASExclusiveCopy.Failure.conflict where !replace {
        } catch NASExclusiveCopy.Failure.changedTarget where replace {}
        let kept = try Data(contentsOf: target)
        precondition(kept == occupied)
        try fm.removeItem(at: target)
        if replace {
            precondition(rename(parkedTarget.path, target.path) == 0)
            let restored = try Data(contentsOf: previousFile)
            precondition(restored == previousBytes)
        }
    }
    let oldPayload = try Data(contentsOf: payload)
    precondition(oldPayload == bytes)
    if replace {
        let displaced = old.appendingPathComponent("previous")
        precondition(!SafeFileOperations.exists(displaced) && rename(target.path, displaced.path) == 0)
        let prepared = try DurableTreeTransfer.prepareLegacyRemovableTree(old, source: source, destination: target,
                                                                    move: move, replace: true, check: {})
        let kept = try Data(contentsOf: displaced.appendingPathComponent(previousFile.lastPathComponent))
        precondition(prepared == nil && kept == previousBytes && !SafeFileOperations.exists(target))
        precondition(rename(displaced.path, target.path) == 0)
        print("PASS leaves an already-displaced original destination in the old journal")
    }
    if tree {
        let retainedSource = fixture.appendingPathComponent("Retained original source")
        try fm.moveItem(at: source, to: retainedSource)
        try fm.copyItem(at: retainedSource, to: source)
        do {
            _ = try DurableTreeTransfer.prepareLegacyRemovableTree(old, source: source, destination: target, move: move, replace: replace, check: {})
            fatalError("Migrated a byte-identical replacement source")
        } catch DurableFileCopy.Failure.changedSource {}
        let unchangedPartial = try Data(contentsOf: payload)
        precondition(unchangedPartial == bytes && SafeFileOperations.exists(target) == replace)
        try fm.removeItem(at: source)
        try fm.moveItem(at: retainedSource, to: source)
        print("PASS refuses a byte-identical replacement source directory without changing the private NTFS stage")
    }
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = [volume.path, "--legacy-file-retry-interrupt"]
    try child.run()
    child.waitUntilExit()
    precondition(child.terminationStatus == 0)
    let published = try Data(contentsOf: targetFile)
    try verifyEmptyFolder(target)
    let retained = try Data(contentsOf: payload)
    precondition(published == bytes && retained == bytes)
    if move { precondition(!SafeFileOperations.exists(source)) }
    let targetBefore = try SelectedFileIdentity(at: target)
    let queue = DurableTransferQueue(directory: queueDirectory)
    let done = runQueue(queue) { $0.state == .completed }
    guard done.id == saved.id, done.engine == "nas-exclusive",
          done.supersededNTFSCheckpoint == nil,
          let undo = try DurableTransferQueue.completion(done) else {
        fatalError("Legacy copy retry failed: \(done.errorMessage ?? "missing result")")
    }
    let targetBytes = try Data(contentsOf: targetFile)
    try verifyEmptyFolder(target)
    precondition(!SafeFileOperations.exists(previousFile))
    precondition(targetBytes == bytes && targetBefore.matches(target) && !SafeFileOperations.exists(payload))
    try undo.undo(move: move)
    let sourceBytes = try Data(contentsOf: sourceFile)
    try verifyEmptyFolder(source)
    precondition(sourceBytes == bytes)
    if replace {
        let restored = try Data(contentsOf: previousFile)
        precondition(restored == previousBytes && !SafeFileOperations.exists(targetFile))
        print("PASS Undo restored the exact previous NTFS target")
    } else {
        precondition(!SafeFileOperations.exists(target))
    }
    print("PASS old NTFS \(tree ? "directory with its empty subfolder" : "file") \(move ? "move" : "copy") retry refused an independent target, migrated the same queue ID, reopened the same destination inode, verified bytes and supported Undo")
    exit(0)
}

if let mode = CommandLine.arguments.last,
   ["--legacy-displaced-cancel", "--legacy-displaced-blocker", "--legacy-displaced-interrupt"].contains(mode) {
    let fixture = volume.deletingLastPathComponent()
    let source = fixture.appendingPathComponent("Incoming replacement")
    let target = volume.appendingPathComponent("Existing target")
    let oldName = "Original 日本語.bin"
    let oldData = Data((0..<(1024 * 1024 + 17)).map { UInt8(truncatingIfNeeded: $0 ^ ($0 >> 13)) })
    let independent = Data("Independent occupied destination".utf8)
    let store = queueDirectory.appendingPathComponent("copy-jobs-v1.json")
    let identityFile = fixture.appendingPathComponent("previous-test.json")
    typealias Job = DurableTransferQueue.Job
    let continuing = ProcessInfo.processInfo.environment["OC_TEST_LEGACY_DISPLACED_RESUME"] == "1"
    func runSavedJob(_ id: UUID, until condition: (Job) -> Bool,
                     completionCheckpoint: ((Job) throws -> Void)? = nil) -> Job {
        let queue = DurableTransferQueue(directory: queueDirectory, completionCheckpoint: completionCheckpoint)
        var job: Job?
        queue.changed = { jobs, _, error in
            precondition(error == nil && jobs.count == 1 && jobs[0].id == id)
            job = jobs[0]
        }
        defer { queue.changed = nil }
        queue.control(id, continuing ? .proceed : .cancel)
        let deadline = DispatchTime.now() + 30
        while DispatchTime.now() < deadline {
            if let job, condition(job) { return job }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        fatalError("Recovery did not reach the expected state: \(job?.errorMessage ?? "missing result")")
    }
    if mode == "--legacy-displaced-blocker" {
        let saved = try JSONDecoder().decode(Job.self, from: Data(contentsOf: identityFile))
        let stopped = runSavedJob(saved.id, until: {
            continuing ? ($0.state == .failed && $0.failure != nil) : ($0.state == .paused && $0.cancellationPending)
        })
        let blocked = try Data(contentsOf: target)
        let backup = URL.nativeFileURL(saved.staging!).appendingPathComponent("previous").appendingPathComponent(oldName)
        let preserved = try Data(contentsOf: backup)
        precondition(stopped.completionRecord == nil && blocked == independent && preserved == oldData)
        print("PASS recovery refuses a foreign destination and preserves the private old target")
        exit(0)
    }
    if mode == "--legacy-displaced-interrupt" {
        let saved = try JSONDecoder().decode(Job.self, from: Data(contentsOf: identityFile))
        let stopped = runSavedJob(saved.id, until: { $0.state == .failed && $0.engine == "nas-exclusive" },
                                  completionCheckpoint: { _ in throw POSIXError(.EIO) })
        precondition(stopped.completionRecord == nil && stopped.supersededNTFSCheckpoint == saved.staging)
        print("PASS replacement published before the simulated receipt error")
        exit(0)
    }
    try fm.createDirectory(at: source.appendingPathComponent("Only empty folder"), withIntermediateDirectories: true)
    try fm.createDirectory(at: target.appendingPathComponent("Empty from original"), withIntermediateDirectories: true)
    try oldData.write(to: target.appendingPathComponent(oldName), options: .withoutOverwriting)
    let old = try DurableTreeTransfer.create(source: source, destination: target, move: false, replace: true)
    do {
        _ = try DurableTreeTransfer.resume(old)
        fatalError("Expected the old replacement rename to be refused")
    } catch DurableFileCopy.Failure.exclusivePublicationUnavailable {}
    let journal = try DurableTreeTransfer.inspect(old)
    precondition(journal.phase == .displacing && journal.previousFingerprint != nil && journal.publishedFingerprint != nil)
    let backup = old.appendingPathComponent("previous")
    // Reproduce a process interruption immediately after displacing the old
    // target. The fixture is the only object touched by this test rename.
    precondition(rename(target.path, backup.path) == 0)
    var saved = Job(source: source.path, destination: target.path)
    saved.state = .failed
    saved.engine = "tree"
    saved.replace = true
    saved.staging = old.path
    saved.ntfsTargetMount = volume.path
    try fm.createDirectory(at: queueDirectory, withIntermediateDirectories: false)
    let jobs = try JSONSerialization.jsonObject(with: JSONEncoder().encode([saved]))
    try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": jobs])
        .write(to: store, options: .withoutOverwriting)
    try JSONEncoder().encode(saved).write(to: identityFile, options: .withoutOverwriting)
    try independent.write(to: target, options: .withoutOverwriting)
    func runChild(_ mode: String) throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = [volume.path, mode]
        try child.run()
        child.waitUntilExit()
        precondition(child.terminationStatus == 0)
    }
    try runChild("--legacy-displaced-blocker")
    try fm.removeItem(at: target)
    if continuing {
        try runChild("--legacy-displaced-interrupt")
        let published = try SelectedFileIdentity(at: target)
        let closed = runSavedJob(saved.id, until: { $0.state == .completed })
        let contents = try fm.contentsOfDirectory(atPath: target.path)
        precondition(published.matches(target) && contents == ["Only empty folder"])
        guard let undo = try DurableTransferQueue.completion(closed) else {
            fatalError("Missing the resumed replacement receipt")
        }
        try undo.undo(move: false)
        let restored = try Data(contentsOf: target.appendingPathComponent(oldName))
        let retained = try Data(contentsOf: backup.appendingPathComponent(oldName))
        let empty = try fm.contentsOfDirectory(atPath: target.appendingPathComponent("Empty from original").path)
        precondition(restored == oldData && retained == oldData && empty.isEmpty &&
                     SafeFileOperations.exists(source.appendingPathComponent("Only empty folder")))
        print("PASS Resume reuses the saved ID and target inode, and Undo restores the original destination")
        exit(0)
    }
    let closed = runSavedJob(saved.id, until: { $0.state == .cancelled })
    let restored = try Data(contentsOf: target.appendingPathComponent(oldName))
    let retained = try Data(contentsOf: backup.appendingPathComponent(oldName))
    let empty = try fm.contentsOfDirectory(atPath: target.appendingPathComponent("Empty from original").path)
    precondition(restored == oldData && retained == oldData && empty.isEmpty &&
                 closed.completionRecord == nil && closed.recoveryPath == backup.path && closed.errorMessage == nil &&
                 SafeFileOperations.exists(source.appendingPathComponent("Only empty folder")))
    precondition(closed.routeDescription.contains(backup.path) &&
                 DurableTransferQueue.shouldRefreshPanes(previous: [saved], current: [closed]))
    let restoredIdentity = try SelectedFileIdentity(at: target)
    let again = try DurableTreeTransfer.resume(old, control: { .cancel }, discardCancelledPayload: true)
    precondition(again.state == .cancelled && again.retainedPrevious == backup && restoredIdentity.matches(target))
    print("PASS cold Cancel restores the byte-exact previous target and empty folder without changing the incoming source")
    print("PASS reopening the cancelled journal neither republishes nor changes the restored inode")
    exit(0)
}

if CommandLine.arguments.last == "--legacy-publication" {
    precondition(NASExclusiveCopy.isFSKitNTFS(volume))
    let source = volume.deletingLastPathComponent().appendingPathComponent("Legacy source")
    let directory = source.appendingPathComponent("Directory-only")
    let empty = "Leerer Ordner 日本語"
    try fm.createDirectory(at: directory.appendingPathComponent(empty), withIntermediateDirectories: true)
    let member = source.appendingPathComponent("Grüsse-日本語.txt")
    let data = Data("legacy publication fixture".utf8)
    try data.write(to: member, options: .withoutOverwriting)
    let file = volume.appendingPathComponent("Legacy file.txt")
    let tree = volume.appendingPathComponent("Legacy tree")
    let fileStage = try DurableFileCopy.create(source: member, destination: file)
    let treeStage = try DurableTreeTransfer.create(source: directory, destination: tree, move: false, replace: false)
    func verifyRefusal(_ action: () throws -> Void) throws {
        do {
            try action()
            fatalError("Expected FSKit exclusive publication refusal")
        } catch DurableFileCopy.Failure.exclusivePublicationUnavailable {
            let failure = HistoryFailure(DurableFileCopy.Failure.exclusivePublicationUnavailable)
            let stored = try JSONDecoder().decode(HistoryFailure.self, from: JSONEncoder().encode(failure))
            precondition(stored.message == L10n.get("transfer_ntfs_legacy_restart"))
        }
    }
    for _ in 0..<2 {
        try verifyRefusal { _ = try DurableFileCopy.resume(fileStage) }
        try verifyRefusal { _ = try DurableTreeTransfer.resume(treeStage) }
        let fileJournal = try DurableFileCopy.inspect(fileStage)
        let treeJournal = try DurableTreeTransfer.inspect(treeStage)
        let filePayload = try Data(contentsOf: fileStage.appendingPathComponent("payload"))
        let treePayload = try fm.contentsOfDirectory(atPath: treeStage.appendingPathComponent("payload").path)
        let original = try Data(contentsOf: member)
        precondition(fileJournal.state == .paused && treeJournal.phase == .paused &&
                     filePayload == data && treePayload == [empty] && original == data &&
                     !SafeFileOperations.exists(file) && !SafeFileOperations.exists(tree))
    }
    print("PASS two failed exclusive publication attempts report the typed localized NTFS limitation and preserve exact file and tree checkpoints")
    let oldTarget = volume.appendingPathComponent("Old publishing tree")
    let oldStage = try DurableTreeTransfer.create(source: directory, destination: oldTarget, move: false, replace: false)
    // Old engines raised POSIX 45 and left the journal in .publishing.
    do {
        _ = try DurableTreeTransfer.resume(oldStage, publish: { _, _ in throw POSIXError(.ENOTSUP) })
        fatalError("Expected old-style publication failure")
    } catch let error as POSIXError where error.code == .ENOTSUP {}
    let persisted = try DurableTreeTransfer.inspect(oldStage)
    precondition(persisted.phase == .publishing)
    let foreign = Data("independent file at the destination name".utf8)
    try foreign.write(to: file, options: .withoutOverwriting)
    try foreign.write(to: tree, options: .withoutOverwriting)
    try foreign.write(to: oldTarget, options: .withoutOverwriting)
    let cancelledFile = try DurableFileCopy.resume(fileStage, control: { .cancel }, discardCancelledPayload: true)
    let cancelledTree = try DurableTreeTransfer.resume(treeStage, control: { .cancel }, discardCancelledPayload: true)
    let cancelledOld = try DurableTreeTransfer.resume(oldStage, control: { .cancel }, discardCancelledPayload: true)
    let original = try Data(contentsOf: member)
    let destinationFile = try Data(contentsOf: file)
    let destinationTree = try Data(contentsOf: tree)
    let destinationOld = try Data(contentsOf: oldTarget)
    precondition(cancelledFile.state == .cancelled && cancelledFile.payloadDiscarded &&
                 cancelledTree.state == .cancelled && cancelledTree.payloadDiscarded &&
                 cancelledOld.state == .cancelled && cancelledOld.payloadDiscarded &&
                 original == data && destinationFile == foreign && destinationTree == foreign && destinationOld == foreign)
    print("PASS cancellation discards only owned staging when independent entries appear after the failed publications")
    let newTarget = volume.appendingPathComponent("Fresh from original.txt")
    let queue = DurableTransferQueue(directory: queueDirectory)
    var current: DurableTransferQueue.Job?
    queue.changed = { jobs, _, error in
        precondition(error == nil)
        current = jobs.first
    }
    queue.enqueue(source: member, destination: newTarget)
    let deadline = DispatchTime.now() + 30
    while current?.state != .completed && current?.state != .failed && DispatchTime.now() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    guard let done = current, done.state == .completed, done.engine == "nas-exclusive",
          let undo = try DurableTransferQueue.completion(done) else {
        fatalError("Fresh NTFS copy failed: \(current?.errorMessage ?? "missing result")")
    }
    let exact = try Data(contentsOf: newTarget)
    precondition(exact == data)
    try undo.undo(move: false)
    let preserved = try Data(contentsOf: member)
    let unrelated = try Data(contentsOf: file)
    precondition(preserved == data && unrelated == foreign && !SafeFileOperations.exists(newTarget))
    print("PASS a fresh transfer from the preserved original uses the current NTFS engine and supports exact Undo")
    exit(0)
}

if let mode = CommandLine.arguments.last,
   ["--fskit-batch-undo-before-receipt", "--fskit-batch-undo-during-copy", "--fskit-batch-undo-preparing"].contains(mode) {
    let root = volume.deletingLastPathComponent()
    let partialCopy = mode == "--fskit-batch-undo-during-copy"
    let preparing = mode == "--fskit-batch-undo-preparing"
    let name = preparing ? "Undo preparation" : (partialCopy ? "Undo partial" : "Undo interrupted")
    guard NASExclusiveCopy.isFSKitNTFS(volume) else { fatalError("Expected owned FSKit NTFS fixture") }
    let batchID = try JSONDecoder().decode(UUID.self, from: Data(contentsOf: root.appendingPathComponent("OwnedUndoBatch.json")))
    let journal = try CommanderRenameJournal(root: root.appendingPathComponent("Batch rename history"), id: batchID)
    let records = try journal.recovery().records
    guard records.count == 1, let record = records.first, record.hasExclusiveRenameStage,
          record.source.path == volume.appendingPathComponent(name + " source.txt").path,
          record.destination.path == volume.appendingPathComponent(name + " destination.txt").path else {
        fatalError("Not an owned NTFS Undo record")
    }
    struct UndoStage: Decodable {
        struct Stage: Decodable { let url: URL }
        let ntfsRenameStage: Stage
    }
    let stage = try JSONDecoder().decode(UndoStage.self, from: JSONEncoder().encode(record)).ntfsRenameStage.url
    guard stage.deletingLastPathComponent().path == volume.path else { fatalError("Not the owned stage") }
    try record.undo(move: true, checkCancellation: {
        if preparing {
            let pending = try fm.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil).contains {
                $0.lastPathComponent.hasPrefix(".OpenCommanderPreparingUndo-") &&
                    fm.fileExists(atPath: $0.appendingPathComponent("exclusive.json").path)
            }
            if pending {
                kill(getpid(), SIGKILL)
                _exit(99)
            }
        }
        if partialCopy {
            var published = stat()
            if lstat(record.source.path, &published) == 0, published.st_size > 0,
               published.st_size < 3 * 1024 * 1024 {
                kill(getpid(), SIGKILL)
                _exit(99)
            }
        }
    }, didRestore: {
        if !partialCopy && !preparing {
            kill(getpid(), SIGKILL)
            _exit(99)
        }
    })
    exit(98)
}

if let mode = CommandLine.arguments.last,
   ["--fskit-before-retention", "--fskit-after-retention", "--fskit-batch-before-retention", "--fskit-batch-after-retention"].contains(mode) {
    let root = volume.deletingLastPathComponent()
    let batch = mode.hasPrefix("--fskit-batch-")
    let parent = batch ? volume : root
    let stage = try JSONDecoder().decode(URL.self, from: Data(contentsOf: root.appendingPathComponent("OwnedRetirementStage.json")))
    let journal = try NASExclusiveCopy.inspect(stage)
    guard NASExclusiveCopy.isFSKitNTFS(volume), stage.deletingLastPathComponent().path == parent.path,
          journal.source == volume.appendingPathComponent(batch ? "Batch recovery source.txt" : "Retirement source.txt").path,
          journal.target == parent.appendingPathComponent(batch ? "Batch recovery target.txt" : "Retirement target.txt").path,
          journal.move == true, journal.ntfsSourceRetention == true else { fatalError("Not an owned NTFS recovery fixture") }
    _ = try NASExclusiveCopy.resume(stage, fault: { checkpoint in
        let stop = mode.hasSuffix("-before-retention") ? checkpoint == .willRetainSource : checkpoint == .retainedSource
        if stop { kill(getpid(), SIGKILL); _exit(99) }
    })
    exit(98)
}

if let mode = CommandLine.arguments.last,
   ["--fskit-pause", "--fskit-active-disconnect", "--fskit-detach-before-selection", "--fskit-offline", "--fskit-wrong-volume",
    "--fskit-read-only", "--fskit-remounted"].contains(mode) {
    setbuf(stdout, nil)
    struct Checkpoint: Codable {
        let jobID: UUID
        let volumeToken: String
        let bytes: Int64
        var interruptedAt: Int64?
    }
    let root = volume.deletingLastPathComponent()
    let source = root.appendingPathComponent("Resume source.bin")
    let target = volume.appendingPathComponent("Fortsetzen 日本語.bin")
    let proof = root.appendingPathComponent("FSKit-checkpoint.json")
    let bytes = Data((0..<(6 * 1024 * 1024)).map { UInt8(truncatingIfNeeded: $0 ^ ($0 >> 13)) })
    let permitPause = DispatchSemaphore(value: 0)
    // Accessed only by the single copy worker.
    var interruptedAt: Int64?
    let detachBeforeSelection = mode == "--fskit-detach-before-selection"
    let disconnectDevice: String?
    if mode == "--fskit-active-disconnect" || detachBeforeSelection {
        var filesystem = statfs()
        guard let device = ProcessInfo.processInfo.environment["OC_TEST_NTFS_DEVICE"],
              statfs(volume.path, &filesystem) == 0 else { fatalError("Missing the verified test disk") }
        let mountedDevice = withUnsafeBytes(of: filesystem.f_mntfromname) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        let mountedPath = withUnsafeBytes(of: filesystem.f_mntonname) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        guard mountedDevice == device, mountedPath == volume.path else {
            fatalError("The mounted disk does not match the verified test disk")
        }
        disconnectDevice = device
    } else {
        disconnectDevice = nil
    }
    func unmountOwnedDisk(_ device: String, force: Bool) {
        let eject = Process()
        eject.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        eject.arguments = force ? ["unmount", "force", device] : ["unmount", device]
        do { try eject.run() }
        catch { fatalError("Could not unmount the owned NTFS fixture: \(error)") }
        eject.waitUntilExit()
        precondition(eject.terminationStatus == 0)
    }
    var queue: DurableTransferQueue!
    queue = DurableTransferQueue(directory: queueDirectory, controlCheckpoint: { job in
        guard !detachBeforeSelection, mode == "--fskit-pause" || disconnectDevice != nil,
              interruptedAt == nil else { return }
        var output = stat()
        guard lstat(target.path, &output) == 0, output.st_size > 0, output.st_size < bytes.count else { return }
        interruptedAt = output.st_size
        if let disconnectDevice {
            unmountOwnedDisk(disconnectDevice, force: true)
            print("PASS forced unmount of the owned NTFS image after \(output.st_size) of \(bytes.count) bytes")
        } else {
            DispatchQueue.main.async { queue.control(job.id, .pause) }
            precondition(permitPause.wait(timeout: .now() + 15) == .success, "Pause was not acknowledged")
        }
    }, destinationSelectionCheckpoint: { _ in
        if detachBeforeSelection, let disconnectDevice { unmountOwnedDisk(disconnectDevice, force: false) }
    })
    var jobs: [DurableTransferQueue.Job] = []
    var sawRetryStart = false
    queue.changed = { current, _, error in
        precondition(error == nil, "Queue persistence failed")
        jobs = current
        if let state = current.first?.state, [.queued, .running].contains(state) { sawRetryStart = true }
        if current.first?.requestedControl == "pause" { permitPause.signal() }
    }
    func awaitJob(_ condition: (DurableTransferQueue.Job) -> Bool) -> DurableTransferQueue.Job {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if jobs.count == 1, let job = jobs.first, condition(job) { return job }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        fatalError("NTFS queue did not reach the expected state: \(jobs.first?.errorMessage ?? String(describing: jobs.first?.state))")
    }
    if mode == "--fskit-pause" || disconnectDevice != nil {
        guard NASExclusiveCopy.isFSKitNTFS(volume), let token = try VolumeIdentity.token(at: volume) else {
            fatalError("No verified FSKit NTFS mount")
        }
        try bytes.write(to: source, options: .withoutOverwriting)
        queue.enqueue(source: source, destination: target)
        let paused = awaitJob { [.paused, .failed, .completed].contains($0.state) }
        if detachBeforeSelection {
            let remains = try fm.contentsOfDirectory(atPath: volume.path)
            let original = try Data(contentsOf: source)
            precondition(paused.state == .paused && paused.needsReconnect && paused.destinationSelectionPending == true &&
                         paused.staging == nil && paused.completionRecord == nil && remains.isEmpty && original == bytes)
            try JSONEncoder().encode(Checkpoint(jobID: paused.id, volumeToken: token, bytes: 0))
                .write(to: proof, options: .withoutOverwriting)
            print("PASS destination selection waits for the original NTFS image without writing to the bare mountpoint")
            exit(0)
        }
        if disconnectDevice != nil {
            let remains = try fm.contentsOfDirectory(atPath: volume.path)
            let original = try Data(contentsOf: source)
            let mountedToken = try VolumeIdentity.token(at: volume)
            guard [.paused, .failed].contains(paused.state), paused.engine == "nas-exclusive",
                  paused.staging != nil, paused.completionRecord == nil, remains.isEmpty, original == bytes,
                  mountedToken != token else { fatalError("Disconnected writer did not stop safely") }
            try JSONEncoder().encode(Checkpoint(jobID: paused.id, volumeToken: token, bytes: paused.bytes,
                                                interruptedAt: interruptedAt))
                .write(to: proof, options: .withoutOverwriting)
            print("PASS active queue stopped without a completion receipt and left the bare mountpoint empty")
            exit(0)
        }
        guard paused.state == .paused, paused.engine == "nas-exclusive", paused.completionRecord == nil,
              paused.bytes > 0, paused.bytes < bytes.count, let stage = paused.staging else {
            fatalError("Expected persisted partial NTFS transfer: \(paused.errorMessage ?? "")")
        }
        let partial = try Data(contentsOf: target)
        let journal = try NASExclusiveCopy.inspect(URL(fileURLWithPath: stage))
        precondition(partial.count == paused.bytes && bytes.prefix(partial.count) == partial &&
                     journal.entries.first?.offset == paused.bytes)
        try JSONEncoder().encode(Checkpoint(jobID: paused.id, volumeToken: token, bytes: paused.bytes))
            .write(to: proof, options: .withoutOverwriting)
        print("PASS original NTFS queue job paused with \(paused.bytes) verified bytes persisted")
    } else {
        let saved = try JSONDecoder().decode(Checkpoint.self, from: Data(contentsOf: proof))
        queue.refresh()
        let paused = awaitJob { [.paused, .failed].contains($0.state) }
        precondition(paused.id == saved.jobID && paused.bytes == saved.bytes && paused.completionRecord == nil)
        if mode == "--fskit-offline" {
            let mountToken = try VolumeIdentity.token(at: volume)
            precondition(mountToken != saved.volumeToken)
            queue.control(saved.jobID, .proceed)
            let waiting = awaitJob { $0.state == .paused && $0.needsReconnect }
            let remains = try fm.contentsOfDirectory(atPath: volume.path)
            let original = try Data(contentsOf: source)
            precondition(waiting.id == saved.jobID && waiting.bytes == saved.bytes && remains.isEmpty && original == bytes)
            print("PASS disconnected restart reports reconnect and leaves the bare mountpoint empty")
        } else if mode == "--fskit-wrong-volume" {
            guard NASExclusiveCopy.isFSKitNTFS(volume), let token = try VolumeIdentity.token(at: volume),
                  token.hasPrefix("ntfs:"), token != saved.volumeToken else { fatalError("Expected a distinct NTFS image") }
            let before = try fm.contentsOfDirectory(atPath: volume.path).sorted()
            queue.control(saved.jobID, .proceed)
            let failed = awaitJob { $0.state == .failed && $0.failure != nil }
            let original = try Data(contentsOf: source)
            let after = try fm.contentsOfDirectory(atPath: volume.path).sorted()
            precondition(failed.id == saved.jobID && failed.bytes == saved.bytes && failed.completionRecord == nil &&
                         failed.failure?.domain == DurableFileCopy.Failure.errorDomain &&
                         failed.failure?.code == DurableFileCopy.Failure.targetVolumeChanged.errorCode &&
                         after == before && original == bytes)
            print("PASS different NTFS volume is reported before accessing its missing checkpoint")
        } else if mode == "--fskit-read-only" {
            let mountToken = try VolumeIdentity.token(at: volume)
            precondition(NASExclusiveCopy.isFSKitNTFS(volume) && mountToken == saved.volumeToken &&
                         CommanderFileProperties.isReadOnlyFileSystem(at: volume))
            let partial = try Data(contentsOf: target)
            precondition(partial.count == saved.bytes && bytes.prefix(partial.count) == partial)
            queue.control(saved.jobID, .proceed)
            let protected = awaitJob { $0.failure?.isReadOnlyFileSystem == true }
            let partialAfter = try Data(contentsOf: target)
            let sourceAfter = try Data(contentsOf: source)
            precondition(protected.id == saved.jobID && protected.bytes == saved.bytes &&
                         protected.staging == paused.staging && protected.completionRecord == nil &&
                         partialAfter == partial && sourceAfter == bytes)
            print("PASS same read-only NTFS volume reports write protection and leaves the staged bytes and source intact")
        } else {
            let mountToken = try VolumeIdentity.token(at: volume)
            precondition(NASExclusiveCopy.isFSKitNTFS(volume) && mountToken == saved.volumeToken)
            if let written = saved.interruptedAt {
                guard let stage = paused.staging, written > 0, written < bytes.count else {
                    fatalError("Missing the interrupted NTFS checkpoint")
                }
                let partial = try Data(contentsOf: target)
                let journal = try NASExclusiveCopy.inspect(URL(fileURLWithPath: stage))
                precondition(partial.count == written && bytes.prefix(partial.count) == partial &&
                             journal.entries.first?.offset == written)
                print("PASS remount preserved the original durable byte offset and exact prefix")
            }
            sawRetryStart = false
            queue.control(saved.jobID, .proceed)
            let done = awaitJob { $0.state == .completed || (sawRetryStart && $0.state == .failed) }
            guard done.id == saved.jobID, done.state == .completed, let undo = try DurableTransferQueue.completion(done) else {
                fatalError("Original NTFS transfer could not be resumed: \(done.errorMessage ?? "")")
            }
            if saved.bytes == 0 { precondition(!done.needsReconnect) }
            let published = try Data(contentsOf: target)
            precondition(published == bytes)
            try undo.undo(move: false)
            let original = try Data(contentsOf: source)
            precondition(original == bytes && !fm.fileExists(atPath: target.path))
            print("PASS same queue ID resumed after remount, copied exact bytes and completed Undo")
        }
    }
    exit(0)
}

if CommandLine.arguments.last == "--fskit-queued-case-alias" {
    precondition(NASExclusiveCopy.isFSKitNTFS(volume))
    let root = volume.deletingLastPathComponent()
    let target = volume.appendingNativePath("Queued case aliases", isDirectory: true)
    try fm.createDirectory(at: target, withIntermediateDirectories: false)
    let sources = [root.appendingNativePath("Case first.bin"), root.appendingNativePath("Case second.bin")]
    let payloads = [Data(repeating: 17, count: 1025), Data(repeating: 39, count: 2053)]
    let destinations = ["Prüfung.txt", "PRÜFUNG.TXT"].map { target.appendingNativePath($0) }
    let coordinator = CommanderTransferCoordinator(limit: 1)
    let queue = DurableTransferQueue(directory: root.appendingNativePath("case-queue"), coordinator: coordinator)
    var jobs: [DurableTransferQueue.Job] = []
    queue.changed = { rows, _, error in
        precondition(error == nil, error ?? "")
        jobs = rows
    }
    func waitFor(_ condition: ([DurableTransferQueue.Job]) -> Bool) {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if jobs.count == 2 && condition(jobs) { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        fatalError("Case-alias fixture did not reach the expected queue state")
    }
    for index in sources.indices {
        try payloads[index].write(to: sources[index], options: .withoutOverwriting)
        queue.enqueue(source: sources[index], destination: destinations[index])
    }
    // The coordinator allows name preparation before its second owner is
    // ready, but no worker can publish a file until both owners register.
    waitFor { $0.allSatisfy { $0.state == .queued && $0.destinationSelectionPending != true } }
    let selected = jobs.map { CommanderLocalReservation.normalized($0.destination) }
    precondition(Set(selected).count == 2 && destinations.allSatisfy { !SafeFileOperations.exists($0) })
    coordinator.register(.cloud) {}
    waitFor { $0.allSatisfy { $0.state == .completed } }
    for index in jobs.indices.reversed() {
        let published = URL.nativeFileURL(jobs[index].destination)
        let bytes = try Data(contentsOf: published)
        precondition(bytes == payloads[index])
        guard let undo = try DurableTransferQueue.completion(jobs[index]) else { fatalError("Missing Undo receipt") }
        try undo.undo(move: false)
        let original = try Data(contentsOf: sources[index])
        precondition(original == payloads[index] && !SafeFileOperations.exists(published))
    }
    print("PASS queued case aliases select distinct NTFS names before publication and Undo each copy")
    exit(0)
}

if CommandLine.arguments.last == "--fskit-chained-undo" {
    guard NASExclusiveCopy.isFSKitNTFS(volume) else { throw CocoaError(.fileWriteUnsupportedScheme) }
    let fixtureName = "OpenCommander-ChainedUndo-QA-" + UUID().uuidString
    let physical = volume.appendingPathComponent(fixtureName, isDirectory: true)
    let local = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(fixtureName, isDirectory: true)
    let manager = FileManager.default
    try manager.createDirectory(at: physical, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: physical) }
    try manager.createDirectory(at: local, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: local) }

    func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else {
            throw NSError(domain: "OpenCommander.NTFSChainFixture", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    func run(_ physical: URL, root: URL, tree: Bool) throws {
        let work = root.appendingPathComponent(tree ? "Tree" : "File", isDirectory: true)
        let origin = work.appendingPathComponent("Original", isDirectory: true)
        let receive = work.appendingPathComponent("Return", isDirectory: true)
        try manager.createDirectory(at: origin, withIntermediateDirectories: true)
        try manager.createDirectory(at: receive, withIntermediateDirectories: true)
        let name = tree ? "Ordner-日本語" : "Grüsse-日本語.txt"
        let original = origin.appendingPathComponent(name, isDirectory: tree)
        let target = physical.appendingPathComponent(name, isDirectory: tree)
        let returned = receive.appendingPathComponent(name, isDirectory: tree)
        let data = Data("OpenCommander NTFS chained undo owned fixture\n".utf8)
        if tree {
            try manager.createDirectory(at: original, withIntermediateDirectories: false)
            try manager.createDirectory(at: original.appendingPathComponent("Empty"), withIntermediateDirectories: false)
        }
        func leaf(_ item: URL) -> URL { tree ? item.appendingPathComponent("Text.txt") : item }
        try data.write(to: leaf(original))
        func move(_ source: URL, _ destination: URL) throws -> FileUndoRecord {
            let stage = try NASExclusiveCopy.create(source: source, target: destination,
                journalParent: destination.deletingLastPathComponent(), move: true)
            let state = try NASExclusiveCopy.resume(stage)
            try require(state == .completed, "source move failed")
            let receipt = try NASExclusiveCopy.verifiedUndo(stage)
            return try JSONDecoder().decode(FileUndoRecord.self, from: JSONEncoder().encode(receipt))
        }
        let first = try move(original, target)
        let second = try move(target, returned)
        let returnedData = try Data(contentsOf: leaf(returned))
        try require(returnedData == data, "returned bytes changed")
        var saved: Data?
        try second.undo(move: true, didRestore: {
            try first.recordNTFSRestoration(from: second, persist: { saved = try JSONEncoder().encode(first) })
        }, persistReplacementUndo: {})
        guard let saved else { throw CocoaError(.fileWriteUnknown) }
        let resumed = try JSONDecoder().decode(FileUndoRecord.self, from: saved)
        try resumed.verifyUnchangedDestination()

        let hold = physical.appendingPathComponent("Retained-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: hold, withIntermediateDirectories: false)
        let genuine = hold.appendingPathComponent(name, isDirectory: tree)
        try manager.moveItem(at: target, to: genuine)
        try manager.copyItem(at: genuine, to: target)
        // A copied ownership xattr is not sufficient to authorize the replacement.
        let descriptor = open(genuine.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw CocoaError(.fileReadUnknown) }
        let marker: Data
        do {
            defer { close(descriptor) }
            marker = try NASExclusiveCopy.owner(descriptor)
        }
        let tagged = marker.withUnsafeBytes {
            setxattr(target.path, "com.opencommander.exclusive-copy", $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        try require(tagged == 0, "could not prepare the independently created target")
        var rejected = false
        do { try resumed.undo(move: true) } catch { rejected = true }
        try require(rejected && !SafeFileOperations.exists(original), "byte-identical replacement accepted")
        try manager.removeItem(at: target)
        try manager.moveItem(at: genuine, to: target)
        try resumed.undo(move: true)
        let restored = try Data(contentsOf: leaf(original))
        try require(restored == data && !SafeFileOperations.exists(target) && !SafeFileOperations.exists(returned),
                    "chained Undo did not restore the original location")
        if tree {
            var folder: ObjCBool = false
            try require(manager.fileExists(atPath: original.appendingPathComponent("Empty").path, isDirectory: &folder)
                        && folder.boolValue, "lost empty directory")
        }
        print("PASS \(tree ? "directory" : "file") chained NTFS Undo after reopening saved provenance; replacement with copied marker refused")
    }

    try run(physical, root: local, tree: false)
    try run(physical, root: local, tree: true)
    exit(0)
}

if CommandLine.arguments.last == "--fskit-publication" {
    setbuf(stdout, nil)
    guard NASExclusiveCopy.isFSKitNTFS(volume) else { fatalError("Fixture did not mount with OpenCommander FSKit") }
    let root = volume.deletingLastPathComponent()
    let source = root.appendingPathComponent("APFS Source")
    let nested = source.appendingPathComponent("Unterordner")
    try fm.createDirectory(at: nested, withIntermediateDirectories: true)
    let file = nested.appendingPathComponent("Grüsse-日本語.txt")
    let content = Data("OpenCommander NTFS queue test".utf8)
    try content.write(to: file, options: .withoutOverwriting)
    do {
        let target = volume.appendingPathComponent("Early NTFS")
        var early = false, planned = false
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: volume,
            earlyProgress: { early = !planned && $0 == content.count && !fm.fileExists(atPath: target.path) },
            planningProgress: { _ in planned = true })
        let manifest = try NASExclusiveCopy.inspect(stage)
        precondition(early && manifest.entries.last?.preparedBytes == Int64(content.count))
        let state = try NASExclusiveCopy.resume(stage)
        let copy = try Data(contentsOf: target.appendingPathComponent("Unterordner/Grüsse-日本語.txt"))
        precondition(state == .completed && copy == content)
        print("PASS early NTFS bytes before inventory and private prefix readback")
    }
    do {
        let many = root.appendingPathComponent("Early APFS source")
        try fm.createDirectory(at: many, withIntermediateDirectories: false)
        for n in 0..<20 {
            try Data(repeating: UInt8(n), count: 8192).write(to: many.appendingPathComponent(String(n)))
        }
        let target = volume.appendingPathComponent("Early paused NTFS")
        let start = ProcessInfo.processInfo.systemUptime
        var first: TimeInterval?
        let stage = try NASExclusiveCopy.create(source: many, target: target, journalParent: volume,
            earlyProgress: { _ in if first == nil { first = ProcessInfo.processInfo.systemUptime - start } })
        let paused = try NASExclusiveCopy.resume(stage, control: { .pause })
        precondition(first != nil && paused == .paused && !fm.fileExists(atPath: target.path))
        let plan = try NASExclusiveCopy.inspect(stage)
        precondition(plan.streamlinedNTFS == true && plan.entries.filter { $0.preparedBytes != nil }.count == 4)
        let completed = try NASExclusiveCopy.resume(stage)
        precondition(completed == .completed)
        for n in 0..<20 {
            let data = try Data(contentsOf: target.appendingPathComponent(String(n)))
            precondition(data == Data(repeating: UInt8(n), count: 8192))
        }
        print("PASS early NTFS 20 files pause, resume, exact bytes, first write ms", Int(first! * 1000))
        // Interrupt while several metadata completions are still buffered.
        // The on-disk chain must be replayable without trusting unsaved work.
        let replay = volume.appendingPathComponent("Replay NTFS")
        let replayStage = try NASExclusiveCopy.create(source: many, target: replay, journalParent: volume)
        var dateWrites = 0
        enum InjectedStop: Error { case interrupted }
        do {
            _ = try NASExclusiveCopy.resume(replayStage, fault: { point in
                if case .writingTargetDates = point {
                    dateWrites += 1
                    if dateWrites == 5 { throw InjectedStop.interrupted }
                }
            })
            fatalError("Missing metadata interruption")
        } catch InjectedStop.interrupted {}
        let saved = try NASExclusiveCopy.inspect(replayStage)
        precondition(saved.entries.allSatisfy { $0.metadataApplied != true })
        let replayResult = try NASExclusiveCopy.resume(replayStage)
        precondition(replayResult == .completed)
        let final = try NASExclusiveCopy.inspect(replayStage)
        precondition(final.entries.allSatisfy { $0.complete && $0.metadataApplied == true })
        for n in 0..<20 {
            let data = try Data(contentsOf: replay.appendingPathComponent(String(n)))
            precondition(data == Data(repeating: UInt8(n), count: 8192))
        }
        print("PASS NTFS replays interrupted metadata batch and commits all checks before success")
        let cancelledTarget = volume.appendingPathComponent("Cancelled NTFS")
        let pending = try NASExclusiveCopy.create(source: many, target: cancelledTarget,
            journalParent: volume, earlyProgress: { _ in })
        let stopped = try NASExclusiveCopy.resume(pending, control: { .cancel }, discardCancelledPayload: true)
        precondition(stopped == .cancelled && !fm.fileExists(atPath: cancelledTarget.path))
        print("PASS early NTFS cancellation without public output")
        let strict = volume.appendingPathComponent("Extra verification")
        let strictStage = try NASExclusiveCopy.create(source: many, target: strict, journalParent: volume,
            extraNTFSChecks: true, earlyProgress: { _ in })
        let strictPlan = try NASExclusiveCopy.inspect(strictStage)
        precondition(strictPlan.streamlinedNTFS == nil && strictPlan.entries.filter { $0.preparedBytes != nil }.count == 20)
        let strictResult = try NASExclusiveCopy.resume(strictStage)
        precondition(strictResult == .completed)
        for n in 0..<20 {
            let data = try Data(contentsOf: strict.appendingPathComponent(String(n)))
            precondition(data == Data(repeating: UInt8(n), count: 8192))
        }
        print("PASS additional NTFS verification and exact bytes")
    }
    do {
        let input = root.appendingPathComponent("Checkpoint source")
        try fm.createDirectory(at: input, withIntermediateDirectories: false)
        let payload = Data(repeating: 42, count: 4 * 1024 * 1024 + 17)
        try payload.write(to: input.appendingPathComponent("payload"))
        let output = volume.appendingPathComponent("Checkpoint copy")
        let stage = try NASExclusiveCopy.create(source: input, target: output, journalParent: volume)
        var pause = false
        let paused = try NASExclusiveCopy.resume(stage, control: { pause ? .pause : .proceed },
            progress: { if $0 > 0 { pause = true } })
        let checkpoint = try NASExclusiveCopy.inspect(stage)
        precondition(paused == .paused && checkpoint.entries.last?.offset == 4 * 1024 * 1024)
        let resumed = try NASExclusiveCopy.resume(stage)
        let bytes = try Data(contentsOf: output.appendingPathComponent("payload"))
        precondition(resumed == .completed && bytes == payload)
        print("PASS NTFS folder resumes after a 4 MiB checkpoint")

        let corrupt = volume.appendingPathComponent("Changed copy")
        let second = try NASExclusiveCopy.create(source: input, target: corrupt, journalParent: volume)
        var altered = false
        do {
            _ = try NASExclusiveCopy.resume(second, fileProgress: { done, _ in
                guard done == 1 && !altered else { return }
                let handle = try! FileHandle(forWritingTo: corrupt.appendingPathComponent("payload"))
                try! handle.write(contentsOf: Data([0]))
                try! handle.close()
                altered = true
            })
            fatalError("Changed NTFS output accepted")
        } catch NASExclusiveCopy.Failure.changedTarget { precondition(altered) }
        print("PASS final NTFS readback rejects a changed destination")
    }
    do {
        let input = root.appendingPathComponent("Portable source")
        let output = volume.appendingPathComponent("Portable copy")
        let folder = input.appendingPathComponent("folder? ")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let pairs = [("plain", "plain"), ("._plain", "%2E_plain"), ("a?", "a%3F"),
                     ("a%3F", "a%253F"), ("text\"", "text%22"), ("file.", "file%2E")]
        for (n, pair) in pairs.enumerated() {
            try Data(repeating: UInt8(n), count: 4096).write(to: folder.appendingPathComponent(pair.0))
        }
        // Empty leaves have no prefilled private prefix. They should be
        // claimed under their final names without a temporary hard link.
        for n in 0..<8 { try Data().write(to: folder.appendingPathComponent("empty-\(n)")) }
        precondition(chflags(folder.appendingPathComponent("._plain").path, UInt32(UF_HIDDEN)) == 0)
        let pending = try NASExclusiveCopy.create(source: input, target: output, journalParent: volume,
                                                  earlyProgress: { _ in })
        let paused = try NASExclusiveCopy.resume(pending, control: { .pause })
        let finished = try NASExclusiveCopy.resume(pending)
        precondition(paused == .paused && finished == .completed)
        for (n, pair) in pairs.enumerated() {
            let original = try Data(contentsOf: folder.appendingPathComponent(pair.0))
            let result = try Data(contentsOf: output.appendingPathComponent("folder%3F%20").appendingPathComponent(pair.1))
            precondition(result == original && original == Data(repeating: UInt8(n), count: 4096))
        }
        for n in 0..<8 {
            let empty = try Data(contentsOf: output.appendingPathComponent("folder%3F%20/empty-\(n)"))
            precondition(empty.isEmpty)
        }
        let returned = root.appendingPathComponent("Returned companion")
        let roundTrip = try DurableFileCopy.create(source: output.appendingPathComponent("folder%3F%20/%2E_plain"),
                                                    destination: returned)
        let copiedBack = try DurableFileCopy.resume(roundTrip)
        var flags = stat()
        let bytes = try Data(contentsOf: returned)
        precondition(copiedBack.state == .completed && lstat(returned.path, &flags) == 0 &&
                     flags.st_flags & UInt32(UF_HIDDEN) != 0 && bytes == Data(repeating: 1, count: 4096))
        print("PASS NTFS hidden metadata restored on APFS with exact payload")
        print("PASS NTFS reserved companions, punctuation, trailing dots/spaces and literal escape names after pause")
    }
    let guardedSource = volume.appendingPathComponent("Keep source if target changes.txt")
    let guardedTarget = root.appendingPathComponent("Edited during move.txt")
    let edited = Data("Independent edit on the APFS target".utf8)
    let queue = DurableTransferQueue(directory: queueDirectory, activityCheckpoint: { job, activity in
        guard activity.phase == .moving, job.source == guardedSource.path else { return }
        do {
            let sourceBeforeRetirement = try Data(contentsOf: guardedSource)
            let destinationBeforeRetirement = try Data(contentsOf: guardedTarget)
            precondition(sourceBeforeRetirement == content && destinationBeforeRetirement == content)
            try edited.write(to: guardedTarget, options: .atomic)
        } catch {
            fatalError("Could not exercise the source-retirement guard: \(error)")
        }
    })
    var jobs: [DurableTransferQueue.Job] = []
    var queueError: String?
    queue.changed = { jobs = $0; queueError = $2 }
    func awaitJob(_ index: Int) throws -> DurableTransferQueue.Job {
        let deadline = Date().addingTimeInterval(25)
        while queueError == nil && Date() < deadline {
            if jobs.indices.contains(index), [.completed, .failed].contains(jobs[index].state) { return jobs[index] }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        throw CocoaError(.fileWriteUnknown)
    }
    let fileTarget = volume.appendingPathComponent(file.lastPathComponent)
    let treeTarget = volume.appendingPathComponent("NTFS Ziel")
    for (index, pair) in [(file, fileTarget), (source, treeTarget)].enumerated() {
        queue.enqueue(source: pair.0, destination: pair.1)
        let job = try awaitJob(index)
        guard job.state == .completed, job.engine == "nas-exclusive" else {
            fputs("FAIL FSKit queue publication: \(job.errorMessage ?? "unknown failure")\n", stderr)
            exit(1)
        }
        let leaf = index == 0 ? fileTarget : treeTarget.appendingPathComponent("Unterordner/" + file.lastPathComponent)
        guard try Data(contentsOf: leaf) == content else { throw CocoaError(.fileReadCorruptFile) }
        print("PASS FSKit queue publishes \(index == 0 ? "file" : "directory tree") byte-exactly")
    }
    queue.enqueueDeletion(source: fileTarget, toTrash: false)
    let deletion = try awaitJob(2)
    guard deletion.state == .completed, let receipt = try DurableTransferQueue.completion(deletion),
          !fm.fileExists(atPath: fileTarget.path) else {
        fputs("FAIL FSKit private deletion: \(deletion.errorMessage ?? "unknown failure")\n", stderr)
        exit(1)
    }
    try receipt.undo(move: true)
    guard try Data(contentsOf: fileTarget) == content else { throw CocoaError(.fileReadCorruptFile) }
    print("PASS FSKit private deletion and Undo restore the exact Unicode file")
    let newContent = Data("New version from APFS".utf8)
    let replacement = root.appendingPathComponent("Replacement.txt")
    try newContent.write(to: replacement, options: .withoutOverwriting)
    // NTFS resolves both spellings to the same existing object.
    let collision = volume.appendingPathComponent("GRÜSSE-日本語.txt")
    queue.enqueue(source: replacement, destination: collision)
    let conflict = try awaitJob(3)
    let conflictTarget = URL(fileURLWithPath: conflict.destination)
    guard conflict.state == .completed, conflictTarget != collision,
          try Data(contentsOf: fileTarget) == content,
          try Data(contentsOf: conflictTarget) == newContent else {
        throw CocoaError(.fileWriteFileExists)
    }
    print("PASS FSKit case-insensitive collision chooses a separate name and preserves the original target")
    queue.enqueue(source: replacement, destination: collision, replace: true)
    let replaced = try awaitJob(4)
    guard replaced.state == .completed, replaced.destination == fileTarget.path,
          try Data(contentsOf: fileTarget) == newContent,
          let replacementReceipt = try DurableTransferQueue.completion(replaced) else {
        fputs("FAIL FSKit replacement: \(replaced.errorMessage ?? "unknown failure")\n", stderr)
        exit(1)
    }
    try replacementReceipt.undo(move: false)
    let restoredNames = try fm.contentsOfDirectory(atPath: volume.path)
    guard try Data(contentsOf: fileTarget) == content,
          try Data(contentsOf: replacement) == newContent,
          restoredNames.contains(fileTarget.lastPathComponent),
          !restoredNames.contains(collision.lastPathComponent) else { throw CocoaError(.fileReadCorruptFile) }
    print("PASS FSKit case-alias replacement and Undo preserve both versions and the stored target spelling")
    let moves: [(from: URL, to: URL, leaf: String?, data: Data)] = [
        (replacement, volume.appendingPathComponent("Moved to NTFS.txt"), nil, newContent),
        (source, volume.appendingPathComponent("Moved to NTFS tree"), "Unterordner/" + file.lastPathComponent, content),
        (fileTarget, root.appendingPathComponent("Moved from NTFS.txt"), nil, content),
        (treeTarget, root.appendingPathComponent("Moved from NTFS tree"), "Unterordner/" + file.lastPathComponent, content)
    ]
    for (index, move) in moves.enumerated() {
        queue.enqueue(source: move.from, destination: move.to, move: true)
        let job = try awaitJob(5 + index)
        let targetLeaf = move.leaf.map { move.to.appendingPathComponent($0) } ?? move.to
        guard job.state == .completed, !fm.fileExists(atPath: move.from.path),
              try Data(contentsOf: targetLeaf) == move.data,
              let moveReceipt = try DurableTransferQueue.completion(job) else {
            fputs("FAIL FSKit move \(index + 1): \(job.errorMessage ?? "source or receipt did not match")\n", stderr)
            exit(1)
        }
        try moveReceipt.undo(move: true)
        let sourceLeaf = move.leaf.map { move.from.appendingPathComponent($0) } ?? move.from
        guard try Data(contentsOf: sourceLeaf) == move.data, !fm.fileExists(atPath: move.to.path) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        print("PASS FSKit move and Undo \(move.from.lastPathComponent)")
    }
    try content.write(to: guardedSource, options: .withoutOverwriting)
    queue.enqueue(source: guardedSource, destination: guardedTarget, move: true)
    let guarded = try awaitJob(5 + moves.count)
    guard guarded.state == .failed, guarded.completionRecord == nil,
          try Data(contentsOf: guardedSource) == content, try Data(contentsOf: guardedTarget) == edited else {
        throw CocoaError(.fileReadCorruptFile)
    }
    print("PASS FSKit move retains the original when the destination changes before source retirement")
    for directory in [false, true] {
        let original = volume.appendingPathComponent(directory ? "Δ-Ordner" : "Δ-Datei.txt")
        let renamed = volume.appendingPathComponent(directory ? "δ-ordner" : "δ-datei.txt")
        let leaf = "Inhalt 日本語.txt"
        if directory { try fm.createDirectory(at: original, withIntermediateDirectories: false) }
        try content.write(to: directory ? original.appendingPathComponent(leaf) : original, options: .withoutOverwriting)
        let originalID = try fm.attributesOfItem(atPath: original.path)[.systemFileNumber] as? NSNumber
        try SafeFileOperations.renameEntry(original, to: renamed)
        let names = try fm.contentsOfDirectory(atPath: volume.path)
        let renamedID = try fm.attributesOfItem(atPath: renamed.path)[.systemFileNumber] as? NSNumber
        let renamedBytes = try Data(contentsOf: directory ? renamed.appendingPathComponent(leaf) : renamed)
        guard originalID != nil, originalID == renamedID,
              names.contains(renamed.lastPathComponent), !names.contains(original.lastPathComponent),
              renamedBytes == content else { throw CocoaError(.fileReadCorruptFile) }
        let receipt = FileUndoRecord(source: original, destination: renamed, replacedBackup: nil)
        let reopened = try JSONDecoder().decode(FileUndoRecord.self, from: JSONEncoder().encode(receipt))
        try reopened.undo(move: true)
        let restoredNames = try fm.contentsOfDirectory(atPath: volume.path)
        let restoredID = try fm.attributesOfItem(atPath: original.path)[.systemFileNumber] as? NSNumber
        let restoredBytes = try Data(contentsOf: directory ? original.appendingPathComponent(leaf) : original)
        guard restoredID == originalID, restoredNames.contains(original.lastPathComponent),
              !restoredNames.contains(renamed.lastPathComponent), restoredBytes == content else {
            throw CocoaError(.fileReadCorruptFile)
        }
        print("PASS FSKit Unicode case-only rename and persisted Undo preserve \(directory ? "directory" : "file") identity and contents")
    }
    let occupied = volume.appendingPathComponent("Unrelated rename target.txt")
    try edited.write(to: occupied, options: .withoutOverwriting)
    do {
        try SafeFileOperations.renameEntry(fileTarget, to: occupied)
        throw POSIXError(.EIO)
    } catch let error as CocoaError where error.code == .fileWriteFileExists {}
    guard try Data(contentsOf: occupied) == edited, try Data(contentsOf: fileTarget) == content else {
        throw CocoaError(.fileReadCorruptFile)
    }
    print("PASS FSKit rename refuses the already occupied independent name")
    func renameIdentity(_ item: URL) throws -> SelectedFileIdentity {
        var info = stat()
        guard lstat(item.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return SelectedFileIdentity(info)
    }
    for (index, directory) in [false, true].enumerated() {
        let oldName = volume.appendingPathComponent(directory ? "Alter Ordner" : "Alte Datei.txt")
        let newName = volume.appendingPathComponent(directory ? "Nouveau dossier 日本語" : "Nouveau fichier 日本語.txt")
        let leaf = "Inhalt.txt"
        let oldLeaf = directory ? oldName.appendingPathComponent(leaf) : oldName
        let newLeaf = directory ? newName.appendingPathComponent(leaf) : newName
        if directory { try fm.createDirectory(at: oldName, withIntermediateDirectories: false) }
        try content.write(to: oldLeaf, options: .withoutOverwriting)
        queue.enqueue(source: oldName, destination: newName, move: true, renamesEntry: true,
                      selectedSource: try renameIdentity(oldName))
        let job = try awaitJob(10 + index)
        guard job.state == .completed, job.destination == newName.path, !fm.fileExists(atPath: oldName.path),
              try Data(contentsOf: newLeaf) == content,
              case .rename(let record) = try DurableTransferQueue.historyOperation(job) else {
            fputs("FAIL FSKit exact-name rename: \(job.errorMessage ?? "unexpected receipt or paths")\n", stderr)
            exit(1)
        }
        let restored = try JSONDecoder().decode(FileUndoRecord.self, from: JSONEncoder().encode(record))
        try restored.undo(move: true)
        guard try Data(contentsOf: oldLeaf) == content, !fm.fileExists(atPath: newName.path) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        print("PASS FSKit exact-name \(directory ? "directory" : "file") rename and persisted history Undo")
    }
    let lateSource = volume.appendingPathComponent("Source protected during queued rename.txt")
    let lateTarget = volume.appendingPathComponent("Late occupied destination.txt")
    try content.write(to: lateSource, options: .withoutOverwriting)
    queue.setForegroundOperationActive(true)
    queue.enqueue(source: lateSource, destination: lateTarget, move: true, renamesEntry: true,
                  selectedSource: try renameIdentity(lateSource))
    try edited.write(to: lateTarget, options: .withoutOverwriting)
    let namesBeforeConflict = try fm.contentsOfDirectory(atPath: volume.path).sorted()
    queue.setForegroundOperationActive(false)
    let lateConflict = try awaitJob(12)
    let namesAfterConflict = try fm.contentsOfDirectory(atPath: volume.path).sorted()
    guard lateConflict.state == .failed, lateConflict.destination == lateTarget.path, lateConflict.completionRecord == nil,
          namesAfterConflict == namesBeforeConflict, try Data(contentsOf: lateSource) == content,
          try Data(contentsOf: lateTarget) == edited else { throw CocoaError(.fileWriteFileExists) }
    print("PASS FSKit queued rename stops at a late conflict without an alternate name or overwrite")
    let retirementSource = volume.appendingPathComponent("Retirement source.txt")
    let retirementTarget = root.appendingPathComponent("Retirement target.txt")
    let stagePointer = root.appendingPathComponent("OwnedRetirementStage.json")
    try content.write(to: retirementSource, options: .withoutOverwriting)
    func runRetirementChild(_ mode: String, stage: URL) throws {
        try JSONEncoder().encode(stage).write(to: stagePointer, options: .atomic)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = [volume.path, mode]
        try child.run()
        let deadline = Date().addingTimeInterval(20)
        while child.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        if child.isRunning { child.terminate(); child.waitUntilExit(); throw POSIXError(.ETIMEDOUT) }
        child.waitUntilExit()
        guard child.terminationReason == .uncaughtSignal, child.terminationStatus == SIGKILL,
              try NASExclusiveCopy.inspect(stage).state == .moving else { throw POSIXError(.EIO) }
    }
    func retireInChild(_ mode: String) throws -> URL {
        let stage = try NASExclusiveCopy.create(source: retirementSource, target: retirementTarget, journalParent: root, move: true)
        try runRetirementChild(mode, stage: stage)
        return stage
    }
    let before = try retireInChild("--fskit-before-retention")
    guard (try? NASExclusiveCopy.verifiedUndo(before)) == nil else { throw CocoaError(.fileReadCorruptFile) }
    let cancelled = try NASExclusiveCopy.resume(before, control: { .cancel }, discardCancelledPayload: true)
    guard cancelled == .cancelled, try Data(contentsOf: retirementSource) == content,
          !fm.fileExists(atPath: retirementTarget.path) else { throw CocoaError(.fileReadCorruptFile) }
    print("PASS FSKit rejects an Undo receipt before source retirement and explicit cancellation protects the original")
    let after = try retireInChild("--fskit-after-retention")
    guard !fm.fileExists(atPath: retirementSource.path), try Data(contentsOf: retirementTarget) == content else {
        throw CocoaError(.fileReadCorruptFile)
    }
    func journalBytes(_ stage: URL) throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: fm.contentsOfDirectory(at: stage, includingPropertiesForKeys: [.isRegularFileKey])
            .filter { try $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true }
            .map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
    }
    let beforeReceipt = try journalBytes(after)
    let afterReceipt = try NASExclusiveCopy.verifiedUndo(after)
    guard try NASExclusiveCopy.inspect(after).state == .moving, try journalBytes(after) == beforeReceipt else {
        throw CocoaError(.fileReadCorruptFile)
    }
    try afterReceipt.undo(move: true)
    guard try Data(contentsOf: retirementSource) == content, !fm.fileExists(atPath: retirementTarget.path) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    print("PASS FSKit reconstructs Undo without a journal write after actual process death at source retirement")

    let batchRoot = root.appendingPathComponent("Batch rename history", isDirectory: true)
    func rename(_ source: String, _ destination: String) throws -> CommanderTools.Rename {
        let original = volume.appendingPathComponent(source)
        return .init(source: original, destination: volume.appendingPathComponent(destination),
                     identity: try CommanderTools.identity(original))
    }
    let originalFile = volume.appendingPathComponent("Batch Prüfen.txt")
    let originalFolder = volume.appendingPathComponent("Batch Ordner")
    try content.write(to: originalFile, options: .withoutOverwriting)
    try fm.createDirectory(at: originalFolder, withIntermediateDirectories: false)
    try edited.write(to: originalFolder.appendingPathComponent("Kind.txt"), options: .withoutOverwriting)
    let rows = try [rename("Batch Prüfen.txt", "Batch 日本語.txt"), rename("Batch Ordner", "Batch Archiv")]
    let batch = try CommanderRenameJournal(root: batchRoot)
    let completed = try CommanderTools.rename(rows, cancel: FileOperationCancellation(), journal: batch)
    let reopened = try CommanderRenameJournal(root: batchRoot, id: batch.id)
    let batchRecovery = try reopened.recovery()
    let merged = try CommanderRenameJournal.merge([], recovery: batchRecovery)
    let repeated = try CommanderRenameJournal.merge(merged, recovery: batchRecovery)
    guard repeated.count == 1, case .move(let recovered) = repeated[0] else { throw CocoaError(.fileReadCorruptFile) }
    guard completed.count == 2, recovered.count == 2, recovered.allSatisfy(\.hasExclusiveRenameStage),
          !fm.fileExists(atPath: originalFile.path), !fm.fileExists(atPath: originalFolder.path),
          try Data(contentsOf: rows[0].destination) == content,
          try Data(contentsOf: rows[1].destination.appendingPathComponent("Kind.txt")) == edited else {
        throw CocoaError(.fileReadCorruptFile)
    }
    for record in recovered.reversed() { try record.undo(move: true, didRestore: { try reopened.finish(record) }) }
    guard try Data(contentsOf: originalFile) == content, try Data(contentsOf: originalFolder.appendingPathComponent("Kind.txt")) == edited,
          rows.allSatisfy({ !fm.fileExists(atPath: $0.destination.path) }), try reopened.recovery().records.isEmpty else {
        throw CocoaError(.fileReadCorruptFile)
    }
    print("PASS FSKit batch rename preserves exact Unicode file and populated directory names and restores both from the reopened journal")

    let collisionRows = try [rename("Batch Prüfen.txt", "Batch 日本語.txt"), rename("Batch Ordner", "Batch Archiv")]
    let collisionBatch = try CommanderRenameJournal(root: batchRoot)
    var observedFirstPublication = false
    do {
        _ = try CommanderTools.rename(collisionRows, cancel: FileOperationCancellation(), journal: collisionBatch, checkpoint: { count in
            guard count == 1 else { return }
            observedFirstPublication = try Data(contentsOf: collisionRows[0].destination) == content
            try content.write(to: collisionRows[1].destination, options: .withoutOverwriting)
        })
        fatalError("A late batch rename collision was overwritten")
    } catch {
        guard observedFirstPublication, try Data(contentsOf: originalFile) == content,
              try Data(contentsOf: originalFolder.appendingPathComponent("Kind.txt")) == edited,
              !fm.fileExists(atPath: collisionRows[0].destination.path), try Data(contentsOf: collisionRows[1].destination) == content,
              try collisionBatch.recovery().records.isEmpty else { throw error }
    }
    print("PASS FSKit late batch collision preserves the foreign target and rolls back the earlier entry")

    let batchSource = volume.appendingPathComponent("Batch recovery source.txt")
    try content.write(to: batchSource, options: .withoutOverwriting)
    for retained in [false, true] {
        let recoveryBatch = try CommanderRenameJournal(root: batchRoot)
        let row = try rename("Batch recovery source.txt", "Batch recovery target.txt")
        let intent = try recoveryBatch.prepare(row)
        let stage = try recoveryBatch.prepareExclusiveRename(intent, checkCancellation: {})
        try runRetirementChild(retained ? "--fskit-batch-after-retention" : "--fskit-batch-before-retention", stage: stage)
        let recovery = try CommanderRenameJournal(root: batchRoot, id: recoveryBatch.id)
        let records = try recovery.recovery().records
        guard records.count == 1, records[0].hasExclusiveRenameStage,
              fm.fileExists(atPath: batchSource.path) == !retained,
              try Data(contentsOf: row.destination) == content else { throw CocoaError(.fileReadCorruptFile) }
        try records[0].undo(move: true, didRestore: { try recovery.finish(records[0]) })
        guard try Data(contentsOf: batchSource) == content, !fm.fileExists(atPath: row.destination.path),
              try recovery.recovery().records.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
    }
    print("PASS FSKit batch recovery after SIGKILL before and after source retirement preserves the original through explicit Undo")

    func interruptUndo(_ batch: CommanderRenameJournal, at mode: String) throws {
        try JSONEncoder().encode(batch.id).write(to: root.appendingPathComponent("OwnedUndoBatch.json"), options: .atomic)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = [volume.path, mode]
        try child.run()
        let deadline = Date().addingTimeInterval(20)
        while child.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        if child.isRunning { child.terminate(); child.waitUntilExit(); throw POSIXError(.ETIMEDOUT) }
        child.waitUntilExit()
        guard child.terminationReason == .uncaughtSignal, child.terminationStatus == SIGKILL else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }
    let undoSource = volume.appendingPathComponent("Undo interrupted source.txt")
    try content.write(to: undoSource, options: .withoutOverwriting)
    let undoRow = try rename("Undo interrupted source.txt", "Undo interrupted destination.txt")
    let undoBatch = try CommanderRenameJournal(root: batchRoot)
    let undoRecords = try CommanderTools.rename([undoRow], cancel: FileOperationCancellation(), journal: undoBatch)
    guard undoRecords.count == 1, undoRecords[0].hasExclusiveRenameStage,
          !fm.fileExists(atPath: undoSource.path), try Data(contentsOf: undoRow.destination) == content else {
        throw CocoaError(.fileReadCorruptFile)
    }
    try interruptUndo(undoBatch, at: "--fskit-batch-undo-before-receipt")
    guard try Data(contentsOf: undoSource) == content, !fm.fileExists(atPath: undoRow.destination.path) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    print("PASS FSKit Undo restored the original before actual SIGKILL at receipt persistence")
    let coldUndo = try CommanderRenameJournal(root: batchRoot, id: undoBatch.id)
    let coldRecovery = try coldUndo.recovery()
    let coldHistory = try CommanderRenameJournal.merge([.move(files: undoRecords)], recovery: coldRecovery)
    guard coldRecovery.records.isEmpty, coldHistory.isEmpty else {
        throw NSError(domain: "OpenCommander.Test", code: 10,
                      userInfo: [NSLocalizedDescriptionKey: "Completed FSKit Undo remained pending after process restart"])
    }
    print("PASS FSKit completed Undo is reconciled without replay or a stale history entry")

    let partialBytes = Data(repeating: 0x9D, count: 3 * 1024 * 1024)
    let partialSource = volume.appendingPathComponent("Undo partial source.txt")
    try partialBytes.write(to: partialSource, options: .withoutOverwriting)
    let partialRow = try rename("Undo partial source.txt", "Undo partial destination.txt")
    let partialBatch = try CommanderRenameJournal(root: batchRoot)
    _ = try CommanderTools.rename([partialRow], cancel: FileOperationCancellation(), journal: partialBatch)
    try interruptUndo(partialBatch, at: "--fskit-batch-undo-during-copy")
    let partial = try Data(contentsOf: partialSource)
    guard !partial.isEmpty, partial.count < partialBytes.count, partial == partialBytes.prefix(partial.count),
          try Data(contentsOf: partialRow.destination) == partialBytes,
          let pending = try partialBatch.recovery().records.first else { throw CocoaError(.fileReadCorruptFile) }
    try pending.undo(move: true, didRestore: { try partialBatch.finish(pending) })
    guard try Data(contentsOf: partialSource) == partialBytes, !fm.fileExists(atPath: partialRow.destination.path),
          try partialBatch.recovery().records.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
    print("PASS FSKit interrupted Undo resumes its own partial file and removes the stale history entry")

    let preparationSource = volume.appendingPathComponent("Undo preparation source.txt")
    try content.write(to: preparationSource, options: .withoutOverwriting)
    let preparationRow = try rename("Undo preparation source.txt", "Undo preparation destination.txt")
    let preparationBatch = try CommanderRenameJournal(root: batchRoot)
    _ = try CommanderTools.rename([preparationRow], cancel: FileOperationCancellation(), journal: preparationBatch)
    try interruptUndo(preparationBatch, at: "--fskit-batch-undo-preparing")
    guard !fm.fileExists(atPath: preparationSource.path), try Data(contentsOf: preparationRow.destination) == content,
          let pendingPreparation = try preparationBatch.recovery().records.first else { throw CocoaError(.fileReadCorruptFile) }
    try pendingPreparation.undo(move: true, didRestore: { try preparationBatch.finish(pendingPreparation) })
    guard try Data(contentsOf: preparationSource) == content, !fm.fileExists(atPath: preparationRow.destination.path),
          try preparationBatch.recovery().records.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
    print("PASS FSKit interruption before reverse journal publication keeps the renamed file and retries safely")
    exit(0)
}

if let mode = CommandLine.arguments.last,
   ["--selected-source-record", "--selected-source-offline", "--selected-source-wrong", "--selected-source-resume"].contains(mode) {
    struct Captured: Codable {
        let id: UUID
        let originalDevice: Int32
        let originalVolume: String
        let expectedEngine: String
    }
    let fixture = volume.deletingLastPathComponent()
    let source = volume.appendingPathComponent("Original Grüsse.txt")
    let targetFolder = fixture.appendingPathComponent("Target", isDirectory: true)
    let target = targetFolder.appendingPathComponent(source.lastPathComponent)
    let evidence = fixture.appendingPathComponent("selected-source-info.json")
    let bytes = Data("exact owned NTFS source for queued Drag and Drop".utf8)
    let queue = DurableTransferQueue(directory: queueDirectory)
    var jobs: [DurableTransferQueue.Job] = []
    queue.changed = { current, _, error in
        precondition(error == nil, "Selected-source queue unavailable")
        jobs = current
    }
    func awaitJob(_ predicate: (DurableTransferQueue.Job) -> Bool) {
        let limit = DispatchTime.now() + 30
        while jobs.first.map(predicate) != true && DispatchTime.now() < limit {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        precondition(jobs.count == 1 && jobs.first.map(predicate) == true, "Selected-source job wait failed")
    }
    if mode == "--selected-source-record" {
        guard let token = try VolumeIdentity.token(at: volume), token.hasPrefix("ntfs:") else { fatalError("No owned NTFS source") }
        try bytes.write(to: source, options: .withoutOverwriting)
        try fm.createDirectory(at: targetFolder, withIntermediateDirectories: false)
        var info = stat()
        precondition(lstat(source.path, &info) == 0)
        let replace = ProcessInfo.processInfo.environment["OC_TEST_NTFS_SELECTION_MODE"] != "--selected-source-file"
        queue.setForegroundOperationActive(true)
        queue.enqueue(source: source, destination: target, replace: replace, selectedSource: SelectedFileIdentity(info))
        awaitJob { $0.state == .queued }
        queue.control(jobs[0].id, .pause)
        awaitJob { $0.state == .paused && $0.staging == nil }
        let saved = Captured(id: jobs[0].id, originalDevice: info.st_dev, originalVolume: token, expectedEngine: replace ? "tree" : "file")
        try JSONEncoder().encode(saved).write(to: evidence, options: .withoutOverwriting)
    } else {
        let saved = try JSONDecoder().decode(Captured.self, from: Data(contentsOf: evidence))
        queue.refresh()
        awaitJob { $0.id == saved.id }
        queue.control(saved.id, .proceed)
        if mode == "--selected-source-offline" {
            awaitJob { $0.state == .paused && $0.needsReconnect }
            precondition(!fm.fileExists(atPath: target.path) && jobs[0].completionRecord == nil)
            print("PASS queued external source remains paused while the original NTFS image is absent")
        } else if mode == "--selected-source-wrong" {
            let copy = try Data(contentsOf: source)
            let token = try VolumeIdentity.token(at: volume)
            precondition(copy == bytes && token?.hasPrefix("ntfs:") == true && token != saved.originalVolume)
            awaitJob { [.failed, .completed].contains($0.state) }
            precondition(jobs[0].state == .failed && jobs[0].staging == nil &&
                         jobs[0].errorKey == "remote_changed" && jobs[0].completionRecord == nil)
            precondition(!fm.fileExists(atPath: target.path))
            let stillExact = try Data(contentsOf: source)
            precondition(stillExact == bytes)
            print("PASS queued external source refuses an otherwise identical NTFS image with another serial")
        } else {
            var info = stat()
            let token = try VolumeIdentity.token(at: volume)
            precondition(lstat(source.path, &info) == 0 && token == saved.originalVolume && info.st_dev != saved.originalDevice)
            awaitJob { $0.state == .completed }
            guard jobs[0].id == saved.id, jobs[0].state == .completed, jobs[0].engine == saved.expectedEngine,
                  let undo = try DurableTransferQueue.completion(jobs[0]) else {
                fatalError("Original selected NTFS source did not resume: \(jobs[0].errorKey ?? "<unknown>")")
            }
            let result = try Data(contentsOf: target)
            let original = try Data(contentsOf: source)
            precondition(result == bytes && original == bytes)
            try undo.undo(move: false)
            precondition(undo.completed && !fm.fileExists(atPath: target.path))
            print("PASS same NTFS source resumes the original queued job after device renumbering and exact Undo (\(saved.expectedEngine))")
        }
    }
    exit(0)
}

if CommandLine.arguments.last == "--exfat-peer-retire-child" {
    let peer = volume.deletingLastPathComponent().appendingPathComponent("peer", isDirectory: true)
    let plan = queueDirectory.appendingPathComponent("retirement-stage.json")
    let stage = try JSONDecoder().decode(URL.self, from: Data(contentsOf: plan))
    let journal = try NASExclusiveCopy.inspect(stage)
    let source = URL(fileURLWithPath: journal.source)
    let target = URL(fileURLWithPath: journal.target)
    let filePair = source.lastPathComponent == "Cold source Grüße.bin" && target.lastPathComponent == "Cold target 日本語.bin"
    let treePair = source.lastPathComponent == "Cold source Grüße" && target.lastPathComponent == "Cold target 日本語"
    guard stage.deletingLastPathComponent() == queueDirectory,
          filePair || treePair,
          Set([source.deletingLastPathComponent().path, target.deletingLastPathComponent().path]) == Set([volume.path, peer.path]),
          try VolumeIdentity.token(at: volume)?.hasPrefix("ntfs:") == true, NASExclusiveCopy.isExFAT(peer) else {
        fatalError("Unexpected child fixture")
    }
    _ = try NASExclusiveCopy.resume(stage, fault: { checkpoint in
        if checkpoint == .retainedSource {
            _ = kill(getpid(), SIGKILL)
        }
    })
    fatalError("Process did not stop at source retention")
}

if let mode = CommandLine.arguments.last, ["--exfat-peer", "--exfat-peer-offline", "--exfat-peer-resume"].contains(mode) {
    setbuf(stdout, nil)
    let peer = volume.deletingLastPathComponent().appendingPathComponent("peer", isDirectory: true)
    let mountedNTFS = try VolumeIdentity.token(at: volume)?.hasPrefix("ntfs:") == true
    guard mountedNTFS == (mode != "--exfat-peer-offline"), NASExclusiveCopy.isExFAT(peer) else {
        fatalError("Unexpected NTFS and exFAT fixture mount state")
    }
    let ntfsSource = volume.appendingPathComponent("NTFS Grüße.bin")
    let exFATTarget = peer.appendingPathComponent("Round trip.bin")
    let ntfsTarget = volume.appendingPathComponent("Return.bin")
    let contents = Data((0..<(3 * 1024 * 1024)).map { UInt8(truncatingIfNeeded: $0) })
    let coldStages = queueDirectory.appendingPathComponent("cold-moves.json")
    let nested = "Unterordner"
    let nestedFile = "Grüße-日本語.bin"
    let emptyFolder = "Leerer Ordner"
    func matchesColdPayload(at entry: URL, tree: Bool) throws -> Bool {
        if !tree { return try Data(contentsOf: entry) == contents }
        let child = entry.appendingPathComponent(nested, isDirectory: true)
        return try Set(fm.contentsOfDirectory(atPath: entry.path)) == Set([nested, emptyFolder]) &&
            fm.contentsOfDirectory(atPath: child.path) == [nestedFile] &&
            fm.contentsOfDirectory(atPath: entry.appendingPathComponent(emptyFolder).path).isEmpty &&
            Data(contentsOf: child.appendingPathComponent(nestedFile)) == contents
    }
    if mode == "--exfat-peer-offline" {
        let stages = try JSONDecoder().decode([URL].self, from: Data(contentsOf: coldStages))
        let initialPeer = try NASExclusiveCopy.rootFingerprint(peer)
        for stage in stages {
            let journal = try NASExclusiveCopy.inspect(stage)
            let sourceIsOffline = URL(fileURLWithPath: journal.source).deletingLastPathComponent() == volume
            for control in [NASExclusiveCopy.Control.proceed, .cancel] {
                do {
                    _ = try NASExclusiveCopy.resume(stage, control: { control }, discardCancelledPayload: true)
                    fatalError("An interrupted move accepted the bare NTFS mountpoint")
                } catch DurableFileCopy.Failure.sourceVolumeChanged where sourceIsOffline {
                } catch DurableFileCopy.Failure.targetVolumeChanged where !sourceIsOffline {}
            }
            let unchanged = try NASExclusiveCopy.inspect(stage)
            precondition(unchanged.state == .moving)
        }
        let finalPeer = try NASExclusiveCopy.rootFingerprint(peer)
        let bareMount = try fm.contentsOfDirectory(atPath: volume.path)
        precondition(initialPeer == finalPeer && bareMount.isEmpty)
        print("PASS offline NTFS source and target are distinguished; Resume and Cancel preserve exFAT and the bare mountpoint")
        exit(0)
    }
    if mode == "--exfat-peer-resume" {
        let stages = try JSONDecoder().decode([URL].self, from: Data(contentsOf: coldStages))
        precondition(stages.count == 4)
        for stage in stages {
            let journal = try NASExclusiveCopy.inspect(stage)
            let source = URL(fileURLWithPath: journal.source)
            let target = URL(fileURLWithPath: journal.target)
            let tree = source.pathExtension.isEmpty
            let newOccupant = Data("New entry under the old source name".utf8)
            let occupantFile: URL
            if tree {
                try fm.createDirectory(at: source, withIntermediateDirectories: false)
                occupantFile = source.appendingPathComponent("Independent control.txt")
            } else {
                occupantFile = source
            }
            try newOccupant.write(to: occupantFile, options: .withoutOverwriting)
            do {
                _ = try NASExclusiveCopy.resume(stage)
                fatalError("Resume accepted a different file at the original source path")
            } catch NASExclusiveCopy.Failure.changedSource {}
            let unchangedSource = try Data(contentsOf: occupantFile)
            let unchangedTarget = try matchesColdPayload(at: target, tree: tree)
            let unchangedJournal = try NASExclusiveCopy.inspect(stage)
            precondition(unchangedSource == newOccupant && unchangedTarget && unchangedJournal.state == .moving)
            try fm.removeItem(at: source)
            let recovered = try NASExclusiveCopy.resume(stage)
            let exactTarget = try matchesColdPayload(at: target, tree: tree)
            precondition(recovered == .completed && exactTarget && !fm.fileExists(atPath: source.path))
            let receipt = try NASExclusiveCopy.verifiedUndo(stage)
            try receipt.undo(move: true)
            let restored = try matchesColdPayload(at: source, tree: tree)
            precondition(restored && !fm.fileExists(atPath: target.path))
            let direction = source.deletingLastPathComponent() == volume ? "NTFS to exFAT" : "exFAT to NTFS"
            let item = tree ? "directory" : "file"
            print("PASS \(direction) \(item) move after SIGKILL and remount rejects a recreated source, reconciles the same journal, and Undo restores exact contents")
        }
        exit(0)
    }
    let canary = Data("Existing target".utf8)
    try contents.write(to: ntfsSource, options: .withoutOverwriting)
    try canary.write(to: exFATTarget, options: .withoutOverwriting)
    let queue = DurableTransferQueue(directory: queueDirectory)
    var jobs: [DurableTransferQueue.Job] = []
    queue.changed = { current, _, error in
        precondition(error == nil, "exFAT and NTFS test queue storage failed")
        jobs = current
    }
    func transfer(_ source: URL, to target: URL, move: Bool = false) -> DurableTransferQueue.Job {
        let previousIDs = Set(jobs.map(\.id))
        queue.enqueue(source: source, destination: target, move: move)
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if let job = jobs.first(where: { !previousIDs.contains($0.id) }) {
                if job.state == .completed { return job }
                if job.state == .failed { fatalError("Transfer failed: \(job.errorMessage ?? "unknown error")") }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        fatalError("Transfer did not complete")
    }
    let first = transfer(ntfsSource, to: exFATTarget)
    let exFATCopy = URL(fileURLWithPath: first.destination)
    let firstBytes = try Data(contentsOf: exFATCopy)
    let keptCanary = try Data(contentsOf: exFATTarget)
    precondition(first.engine == "nas-exclusive" && exFATCopy != exFATTarget &&
                 firstBytes == contents && keptCanary == canary && first.completionNotice == nil)
    print("PASS NTFS to exFAT through queue keeps both names and copies exact Unicode file bytes")
    let second = transfer(exFATCopy, to: ntfsTarget)
    let secondBytes = try Data(contentsOf: ntfsTarget)
    precondition(second.engine == "nas-exclusive" && secondBytes == contents && second.completionNotice == nil)
    guard let reverseUndo = try DurableTransferQueue.completion(second),
          let forwardUndo = try DurableTransferQueue.completion(first) else { fatalError("Missing verified copy receipt") }
    try reverseUndo.undo(move: false)
    try forwardUndo.undo(move: false)
    let sourceAfterUndo = try Data(contentsOf: ntfsSource)
    let canaryAfterUndo = try Data(contentsOf: exFATTarget)
    precondition(!fm.fileExists(atPath: ntfsTarget.path) && !fm.fileExists(atPath: exFATCopy.path) &&
                 sourceAfterUndo == contents && canaryAfterUndo == canary)
    print("PASS exFAT to NTFS round trip and both Undo operations preserve the source and prior target")

    let tree = peer.appendingPathComponent("Ordner", isDirectory: true)
    let member = "日本語.txt"
    try fm.createDirectory(at: tree, withIntermediateDirectories: false)
    try Data().write(to: tree.appendingPathComponent(member), options: .withoutOverwriting)
    let ntfsTree = volume.appendingPathComponent("Ordner", isDirectory: true)
    let treeJob = transfer(tree, to: ntfsTree)
    let treeMember = try Data(contentsOf: ntfsTree.appendingPathComponent(member))
    precondition(treeJob.engine == "nas-exclusive" && treeMember.isEmpty)
    print("PASS exFAT to NTFS queue copies a directory with an empty Unicode file")

    for (sourceParent, label) in [(volume, "NTFS"), (peer, "exFAT")] {
        let source = sourceParent.appendingPathComponent("Ordinary hidden files", isDirectory: true)
        let target = volume.deletingLastPathComponent().appendingPathComponent(label + " hidden round trip", isDirectory: true)
        let hiddenName = "._Ordinary.txt"
        let hiddenBytes = Data("An independent file with a dot-underscore name".utf8)
        let controlBytes = Data("Visible test file".utf8)
        let control = source.appendingPathComponent("Control.txt")
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        try hiddenBytes.write(to: source.appendingPathComponent(hiddenName), options: .withoutOverwriting)
        try controlBytes.write(to: control, options: .withoutOverwriting)
        if label == "exFAT" {
            let mode = Data("640".utf8)
            let stored = mode.withUnsafeBytes {
                setxattr(control.path, "com.opencommander.posix-mode-v1", $0.baseAddress, $0.count, 0, XATTR_CREATE)
            }
            precondition(stored == 0)
        }
        let listing = try NativeDirectoryContents.localBrowserChildren(of: source)
        precondition(Set((listing ?? []).map(\.lastPathComponent)) == [hiddenName, "Control.txt"],
                     "The browser must preserve ordinary dot-underscore files and exclude AppleDouble companions")
        let copied = transfer(source, to: target)
        let filesMatch = try Data(contentsOf: target.appendingPathComponent(hiddenName)) == hiddenBytes &&
            Data(contentsOf: target.appendingPathComponent("Control.txt")) == controlBytes &&
            Data(contentsOf: source.appendingPathComponent(hiddenName)) == hiddenBytes
        precondition(copied.engine == "tree" && filesMatch)
        if label == "exFAT" {
            var published = stat()
            precondition(lstat(target.appendingPathComponent("Control.txt").path, &published) == 0 &&
                published.st_mode & 0o777 == 0o640, "The private APFS stage must restore the portable exFAT mode")
        }
        guard let receipt = try DurableTransferQueue.completion(copied) else { fatalError("Missing verified hidden-copy receipt") }
        try receipt.undo(move: false)
        let sourceAfterUndo = try Data(contentsOf: source.appendingPathComponent(hiddenName))
        precondition(!fm.fileExists(atPath: target.path) && sourceAfterUndo == hiddenBytes)
        print("PASS \(label) to APFS includes ordinary dot-underscore data and Undo preserves the source")
    }

    for (sourceParent, destinationParent) in [(volume, peer), (peer, volume)] {
        let moveSource = sourceParent.appendingPathComponent("Move Grüße.bin")
        let moveTarget = destinationParent.appendingPathComponent("Moved 日本語.bin")
        try contents.write(to: moveSource, options: .withoutOverwriting)
        var sourceStat = stat()
        precondition(lstat(moveSource.path, &sourceStat) == 0)
        let moved = transfer(moveSource, to: moveTarget, move: true)
        let movedBytes = try Data(contentsOf: moveTarget)
        precondition(moved.engine == "nas-exclusive" && movedBytes == contents && !fm.fileExists(atPath: moveSource.path))
        if destinationParent == volume {
            var mode = [UInt8](repeating: 0, count: 4)
            let count = getxattr(moveTarget.path, "com.opencommander.posix-mode-v1", &mode, mode.count, 0, 0)
            let sourceMode = String(sourceStat.st_mode & 0o777, radix: 8)
            let storedMode = count > 0 ? String(decoding: mode.prefix(count), as: UTF8.self) : ""
            precondition(storedMode == sourceMode,
                         "NTFS must retain the exFAT mode \(sourceMode) in portable metadata, recorded \(storedMode)")
        }
        guard let undo = try DurableTransferQueue.completion(moved) else { fatalError("Missing verified move receipt") }
        try undo.undo(move: true)
        let restored = try Data(contentsOf: moveSource)
        precondition(restored == contents && !fm.fileExists(atPath: moveTarget.path))
        print("PASS \(sourceParent == volume ? "NTFS to exFAT" : "exFAT to NTFS") queue move and Undo restore exact bytes")
    }
    var stages: [URL] = []
    let plan = queueDirectory.appendingPathComponent("retirement-stage.json")
    let coldMoves = [(volume, peer, false), (peer, volume, false), (volume, peer, true), (peer, volume, true)]
    for (sourceParent, targetParent, tree) in coldMoves {
        let source = sourceParent.appendingPathComponent(tree ? "Cold source Grüße" : "Cold source Grüße.bin", isDirectory: tree)
        let target = targetParent.appendingPathComponent(tree ? "Cold target 日本語" : "Cold target 日本語.bin", isDirectory: tree)
        if tree {
            let child = source.appendingPathComponent(nested, isDirectory: true)
            try fm.createDirectory(at: child, withIntermediateDirectories: true)
            try fm.createDirectory(at: source.appendingPathComponent(emptyFolder), withIntermediateDirectories: false)
            try contents.write(to: child.appendingPathComponent(nestedFile), options: .withoutOverwriting)
        } else {
            try contents.write(to: source, options: .withoutOverwriting)
        }
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: queueDirectory,
                                                 move: true, privateExFATJournal: true)
        try JSONEncoder().encode(stage).write(to: plan, options: .atomic)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = [volume.path, "--exfat-peer-retire-child"]
        try child.run()
        child.waitUntilExit()
        precondition(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL)
        let interrupted = try NASExclusiveCopy.inspect(stage)
        let published = try matchesColdPayload(at: target, tree: tree)
        precondition(interrupted.state == .moving && !fm.fileExists(atPath: source.path) && published)
        print("PASS isolated child received SIGKILL after verified publication and source retention")
        stages.append(stage)
    }
    try JSONEncoder().encode(stages).write(to: coldStages, options: .atomic)
    exit(0)
}

enum QueueTarget { case absent, replacement, readOnly, original }

func reconcileQueue(_ target: QueueTarget) throws {
    let queue = DurableTransferQueue(directory: queueDirectory)
    var jobs: [DurableTransferQueue.Job] = []
    queue.changed = { current, _, error in
        precondition(error == nil, "NTFS test queue storage failed")
        jobs = current
    }
    func waitFor(_ predicate: () -> Bool) {
        let deadline = Date().addingTimeInterval(20)
        while !predicate() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        precondition(predicate(), "NTFS test queue did not reach the expected state: \(jobs.map(\.state))")
    }
    queue.refresh()
    waitFor { jobs.count == 2 }
    let copyID = jobs[0].id, cancelID = jobs[1].id
    let copyTarget = URL(fileURLWithPath: jobs[0].destination), cancelTarget = URL(fileURLWithPath: jobs[1].destination)
    let cancelPayload = URL(fileURLWithPath: jobs[1].staging!).appendingPathComponent("payload")
    let source = URL(fileURLWithPath: jobs[0].source)
    let canary = copyTarget.deletingLastPathComponent().appendingPathComponent("unrelated.txt")
    let canaryBytes = Data("Unrelated test file".utf8)
    if target == .absent {
        // The underlying APFS mountpoint must not receive substitute data.
        let before = try fm.contentsOfDirectory(atPath: volume.path)
        precondition(before.isEmpty)
        queue.control(copyID, .proceed)
        queue.control(cancelID, .cancel)
        waitFor { jobs[0].state == .failed && jobs[1].state == .paused && jobs[1].cancellationPending && jobs[1].failure != nil }
        precondition(jobs[0].errorMessage == L10n.get("history_error_missing"))
        precondition(jobs[1].statusKey == "transfer_cancel_recovery" && !jobs[1].canForget)
        precondition(jobs.allSatisfy { $0.bytes > 0 && $0.staging != nil && $0.completionRecord == nil })
        precondition(queue.conflicts(writing: [cancelTarget]))
        let after = try fm.contentsOfDirectory(atPath: volume.path)
        precondition(after.isEmpty)
        print("PASS detached NTFS retry reports missing target; cancellation remains pending and APFS mountpoint stays empty")
    } else if target == .readOnly {
        let ids = jobs.map(\.id), bytes = jobs.map(\.bytes), stages = jobs.map(\.staging)
        precondition(jobs[1].cancellationPending)
        queue.control(copyID, .proceed)
        queue.control(cancelID, .proceed)
        let readOnly = L10n.get("history_error_readonly")
        waitFor {
            jobs[0].state == .failed && jobs[1].state == .paused && jobs[1].cancellationPending &&
                jobs.allSatisfy { $0.failure?.isReadOnlyFileSystem == true && $0.errorMessage == readOnly }
        }
        precondition(jobs.map(\.id) == ids && jobs.map(\.bytes) == bytes && jobs.map(\.staging) == stages)
        precondition(jobs.allSatisfy { $0.completionRecord == nil && !$0.canForget })
        precondition(queue.conflicts(writing: [cancelTarget]) && fm.fileExists(atPath: cancelPayload.path))
        precondition(!fm.fileExists(atPath: copyTarget.path) && !fm.fileExists(atPath: cancelTarget.path))
        print("PASS original read-only NTFS reports write protection for resume and deferred cancel; both jobs and partials remain recoverable")
    } else if target == .replacement {
        let code = DurableFileCopy.Failure.targetVolumeChanged.rawValue
        let ids = jobs.map(\.id)
        let priorBytes = jobs.map(\.bytes)
        queue.control(copyID, .proceed)
        queue.control(cancelID, .proceed)
        waitFor {
            jobs[0].state == .failed && jobs[0].failure?.code == code &&
                jobs[1].state == .paused && jobs[1].cancellationPending && jobs[1].failure?.code == code
        }
        precondition(jobs.map(\.id) == ids && jobs.map(\.bytes) == priorBytes)
        precondition(jobs.allSatisfy { $0.completionRecord == nil && !$0.canForget })
        precondition(queue.conflicts(writing: [cancelTarget]))
        precondition(fm.fileExists(atPath: cancelPayload.path))
        print("PASS replacement NTFS refuses queued resume and deferred cancellation; original jobs retain progress and reservations")
    } else {
        precondition(jobs[0].state == .failed && jobs[1].state == .paused && jobs[1].cancellationPending)
        precondition(fm.fileExists(atPath: cancelPayload.path))
        queue.control(copyID, .proceed)
        queue.control(cancelID, .proceed)
        waitFor { jobs[0].state == .completed && jobs[1].state == .cancelled }
        let exactCopy = try Data(contentsOf: copyTarget)
        let exactSource = try Data(contentsOf: source)
        let unrelated = try Data(contentsOf: canary)
        precondition(exactCopy == exactSource && unrelated == canaryBytes)
        precondition(!jobs[1].cancellationPending && jobs[1].filePayloadDiscarded == true && jobs[1].completionRecord == nil)
        precondition(!fm.fileExists(atPath: cancelPayload.path) && !fm.fileExists(atPath: cancelTarget.path))
        print("PASS same NTFS image: cold queue retry completes exact copy and deferred Cancel removes only its owned partial")
    }
}

if CommandLine.arguments.last == "--offline" {
    try reconcileQueue(.absent)
    exit(0)
}
if CommandLine.arguments.last == "--read-only-original" {
    let info = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: resumeInfo))
    let fileStage = URL(fileURLWithPath: info["stage"]!), treeStage = URL(fileURLWithPath: info["treeStage"]!)
    let directory = URL(fileURLWithPath: info["target"]!).deletingLastPathComponent()
    precondition(CommanderFileProperties.isReadOnlyFileSystem(at: directory))
    guard let original = try DurableFileCopy.inspect(fileStage).targetVolume,
          original.hasPrefix("ntfs:"), try VolumeIdentity.matches(original, at: directory),
          try DurableTreeTransfer.inspect(treeStage).targetVolume == original else {
        fatalError("Read-only mount did not expose the original NTFS serial")
    }
    let before = try SafeFileOperations.snapshot(directory, rootName: "same-ntfs-readonly")
    try reconcileQueue(.readOnly)
    do {
        _ = try DurableTreeTransfer.resume(treeStage)
        fatalError("Tree write began on read-only NTFS")
    } catch {
        precondition(HistoryFailure(error).isReadOnlyFileSystem)
    }
    let after = try SafeFileOperations.snapshot(directory, rootName: "same-ntfs-readonly")
    precondition(before == after)
    print("PASS original read-only NTFS refuses tree continuation and preserves the exact target inventory")
    exit(0)
}
if CommandLine.arguments.last == "--wrong-volume" {
    let info = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: resumeInfo))
    let fileStage = URL(fileURLWithPath: info["stage"]!), treeStage = URL(fileURLWithPath: info["treeStage"]!)
    let directory = URL(fileURLWithPath: info["target"]!).deletingLastPathComponent()
    let original = try DurableFileCopy.inspect(fileStage).targetVolume
    let replacement = try VolumeIdentity.token(at: directory)
    guard let original, let replacement, original.hasPrefix("ntfs:"), replacement.hasPrefix("ntfs:"),
          original != replacement, try DurableTreeTransfer.inspect(treeStage).targetVolume == original else {
        fatalError("Replacement must be a different NTFS serial with the same journals")
    }
    let before = try SafeFileOperations.snapshot(directory, rootName: "ntfs-replacement")
    try reconcileQueue(.replacement)
    do {
        _ = try DurableTreeTransfer.resume(treeStage)
        fatalError("Tree resumed on the replacement NTFS image")
    } catch DurableFileCopy.Failure.targetVolumeChanged {}
    let after = try SafeFileOperations.snapshot(directory, rootName: "ntfs-replacement")
    precondition(before == after, "Replacement files, metadata or inventory changed")
    print("PASS file and tree refuse a different NTFS serial with identical journal paths; replacement data remains exact")
    exit(0)
}
if CommandLine.arguments.last == "--resume" {
    let info = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: resumeInfo))
    let stage = URL(fileURLWithPath: info["stage"]!), target = URL(fileURLWithPath: info["target"]!)
    print("REMOUNT volumeUUID=\(String(describing: try volume.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString))")
    let journal = try DurableFileCopy.inspect(stage)
    print("JOURNAL UUID=\(String(describing: journal.targetVolume)), device=\(journal.targetDevice), state=\(journal.state)")
    print("CURRENT parent UUID=\(String(describing: try target.deletingLastPathComponent().resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString))")
    for url in [stage, stage.appendingPathComponent("worker.lock"), stage.appendingPathComponent("payload")] {
        var info = stat(); let result = lstat(url.path, &info)
        print("STAT \(url.lastPathComponent): result=\(result), mode=\(String(info.st_mode, radix: 8)), uid=\(info.st_uid), dev=\(info.st_dev), inode=\(info.st_ino), links=\(info.st_nlink)")
    }
    fflush(stdout)
    try reconcileQueue(.original)
    let treeStage = URL(fileURLWithPath: info["treeStage"]!), treeSource = URL(fileURLWithPath: info["treeSource"]!), treeTarget = URL(fileURLWithPath: info["treeTarget"]!)
    let savedTree = try DurableTreeTransfer.inspect(treeStage)
    guard savedTree.version == 2, savedTree.phase == .paused,
          savedTree.entries.contains(where: { $0.stage != nil }) else { fatalError("No persisted tree checkpoint") }
    guard try DurableTreeTransfer.resume(treeStage).state == .completed,
          try SafeFileOperations.snapshot(treeSource, rootName: "ntfs-remount", contentOnly: true) == SafeFileOperations.snapshot(treeTarget, rootName: "ntfs-remount", contentOnly: true) else { fatalError("NTFS tree remount bytes differ") }
    print("PASS version-2 tree checkpoints resume after full NTFS detach/reattach with exact recursive bytes")
    let undo = try DurableTreeTransfer.verifiedCopyUndo(treeStage, displaySource: treeSource.path)
    try undo.undo(move: false)
    guard !SafeFileOperations.exists(treeTarget), SafeFileOperations.exists(treeSource) else { fatalError("NTFS tree Undo failed") }
    print("PASS remounted NTFS tree verified Undo preserves original source")
    exit(0)
}
let source = URL(fileURLWithPath: "/private/tmp/OpenCommander-APFS-Queue-" + UUID().uuidString)
let destination = volume.appendingPathComponent("OpenCommander-External-" + UUID().uuidString)
try fm.createDirectory(at: source.appendingPathComponent("Unterordner"), withIntermediateDirectories: true)
try fm.createDirectory(at: destination, withIntermediateDirectories: false)
defer { try? fm.removeItem(at: source) }
let file = source.appendingPathComponent("Grüsse.txt"), bytes = Data("APFS to NTFS metadata and durable transfer fixture".utf8)
try bytes.write(to: file)
try fm.setAttributes([.posixPermissions: 0o600, .modificationDate: Date(timeIntervalSince1970: 1_700_000_000.125)], ofItemAtPath: file.path)
try bytes.write(to: source.appendingPathComponent("Unterordner/.hidden"))
let metadata = try volume.resourceValues(forKeys: [.volumeSupportsAccessPermissionsKey, .volumeLocalizedFormatDescriptionKey])
print("FIXTURE capabilities: permissions=\(String(describing: metadata.volumeSupportsAccessPermissions)), format=\(metadata.volumeLocalizedFormatDescription ?? "unknown")"); fflush(stdout)
var fs = statfs(); _ = statfs(volume.path, &fs)
let type = withUnsafePointer(to: &fs.f_fstypename) { $0.withMemoryRebound(to: CChar.self, capacity: 16) { String(cString: $0) } }
let device = withUnsafePointer(to: &fs.f_mntfromname) { $0.withMemoryRebound(to: CChar.self, capacity: 1024) { String(cString: $0) } }
print("MOUNT type=\(type), source=\(device), stable=\(String(describing: try VolumeIdentity.token(at: volume)))"); fflush(stdout)
var failures = 0
func test(_ name: String, _ action: () throws -> Void) {
    do { try action(); print("PASS " + name) }
    catch { failures += 1; print("FAIL \(name): \(error)") }
    fflush(stdout)
}
test("Foundation APFS→NTFS regular file") {
    let target = destination.appendingPathComponent("foundation.txt")
    try fm.copyItem(at: file, to: target)
    guard try Data(contentsOf: target) == bytes else { throw CocoaError(.fileReadCorruptFile) }
}
test("Foundation APFS→NTFS folder") {
    let target = destination.appendingPathComponent("foundation-tree")
    try fm.copyItem(at: source, to: target)
    guard try Data(contentsOf: target.appendingPathComponent("Unterordner/.hidden")) == bytes else { throw CocoaError(.fileReadCorruptFile) }
}
test("Durable regular APFS→NTFS copy") {
    let target = destination.appendingPathComponent("durable.txt")
    let stage = try DurableFileCopy.create(source: file, destination: target)
    guard try DurableFileCopy.resume(stage).state == .completed, try Data(contentsOf: target) == bytes else { throw CocoaError(.fileReadCorruptFile) }
}
test("Durable tree APFS→NTFS copy") {
    let target = destination.appendingPathComponent("durable-tree")
    let stage = try DurableTreeTransfer.create(source: source, destination: target, move: false, replace: false)
    guard try DurableTreeTransfer.resume(stage).state == .completed,
        try Data(contentsOf: target.appendingPathComponent("Unterordner/.hidden")) == bytes else { throw CocoaError(.fileReadCorruptFile) }
}
test("NTFS queued private deletion and Undo preserve a Unicode file") {
    let target = destination.appendingPathComponent("Löschen-日本語.txt")
    try fm.copyItem(at: file, to: target)
    let deletionQueue = DurableTransferQueue(directory: volume.deletingLastPathComponent().appendingPathComponent("delete-queue"))
    var result: DurableTransferQueue.Job?
    deletionQueue.changed = { jobs, _, _ in result = jobs.first }
    deletionQueue.enqueueDeletion(source: target, toTrash: false)
    let deadline = Date().addingTimeInterval(20)
    while result?.state != .completed && result?.state != .failed && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    guard let result, result.state == .completed,
          let receipt = try DurableTransferQueue.completion(result),
          !fm.fileExists(atPath: target.path) else {
        throw NSError(domain: "NTFSDeletionTest", code: result?.failure?.code ?? 1,
                      userInfo: [NSLocalizedDescriptionKey: result?.errorMessage ?? "Deletion did not complete"])
    }
    try receipt.undo(move: true)
    guard try Data(contentsOf: target) == bytes else { throw CocoaError(.fileReadCorruptFile) }
}
print("External filesystem fixture retained at \(destination.path)")
let continuedSource = volume.deletingLastPathComponent().appendingPathComponent("resume-source.bin")
try Data(repeating: 37, count: 3 * 1024 * 1024).write(to: continuedSource)
let continuedTarget = destination.appendingPathComponent("resume-target.bin")
let continuedStage = try DurableFileCopy.create(source: continuedSource, destination: continuedTarget)
var count: Int64 = 0
let paused = try DurableFileCopy.resume(continuedStage, control: { count > 0 ? .pause : .proceed }, progress: { bytes, _ in count = bytes })
guard paused.state == .paused else { fatalError("NTFS fixture did not pause") }
let cancelTarget = destination.appendingPathComponent("cancel-target.bin")
let cancelStage = try DurableFileCopy.create(source: continuedSource, destination: cancelTarget)
var cancelBytes: Int64 = 0
let cancelPaused = try DurableFileCopy.resume(cancelStage, control: { cancelBytes > 0 ? .pause : .proceed },
    progress: { copied, _ in cancelBytes = copied })
precondition(cancelPaused.state == .paused && cancelPaused.bytes > 0)
try Data("Unrelated test file".utf8).write(to: destination.appendingPathComponent("unrelated.txt"))
try fm.createDirectory(at: queueDirectory, withIntermediateDirectories: false)
var queuedCopy = DurableTransferQueue.Job(source: continuedSource.path, destination: continuedTarget.path)
queuedCopy.state = .paused; queuedCopy.engine = "file"; queuedCopy.staging = continuedStage.path; queuedCopy.bytes = paused.bytes
var queuedCancel = DurableTransferQueue.Job(source: continuedSource.path, destination: cancelTarget.path)
queuedCancel.state = .paused; queuedCancel.engine = "file"; queuedCancel.staging = cancelStage.path; queuedCancel.bytes = cancelPaused.bytes
let jobs = try JSONSerialization.jsonObject(with: JSONEncoder().encode([queuedCopy, queuedCancel]))
try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": jobs])
    .write(to: queueDirectory.appendingPathComponent("copy-jobs-v1.json"))
let treeSource = volume.deletingLastPathComponent().appendingPathComponent("resume-tree-source")
try fm.createDirectory(at: treeSource, withIntermediateDirectories: false)
try Data(repeating: 61, count: 3 * 1024 * 1024).write(to: treeSource.appendingPathComponent("Grüsse.bin"))
try Data("second exact file 日本語".utf8).write(to: treeSource.appendingPathComponent("zweite.txt"))
let treeTarget = destination.appendingPathComponent("resume-tree-target")
let treeStage = try DurableTreeTransfer.create(source: treeSource, destination: treeTarget, move: false, replace: false)
var treeCount: Int64 = 0
let treePaused = try DurableTreeTransfer.resume(treeStage, control: { treeCount > 0 ? .pause : .proceed }, progress: { bytes, _ in treeCount = bytes })
guard treePaused.state == .paused, !SafeFileOperations.exists(treeTarget) else { fatalError("Tree did not pause privately") }
print("PASS NTFS tree paused with per-entry recovery checkpoints and unpublished destination")
try JSONEncoder().encode(["source": continuedSource.path, "target": continuedTarget.path, "stage": continuedStage.path,
    "treeSource": treeSource.path, "treeTarget": treeTarget.path, "treeStage": treeStage.path]).write(to: resumeInfo)
print("PAUSED volumeUUID=\(String(describing: try volume.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString)), bytes=\(count)")
exit(failures == 0 ? 0 : 1)
