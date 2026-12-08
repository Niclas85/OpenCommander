import Foundation
import Darwin

private struct CrossCopyCrashFailure: Error { let reason: String }
@MainActor enum CrossCopyCrashQA {
    private struct Spec: Codable { let source, target: CloudConnection; let checkpoint: UUID; let phase: String }
    private static func context(_ root: URL, checkpoint: (@MainActor (String) -> Void)? = nil) throws -> (Backend, Backend, CloudTransferCheckpoints, CloudTransferCheckpoints.Roots, Spec) {
        guard root.path.hasPrefix("/private/tmp/OpenCommander-CrossCopyCrash-"),
              UUID(uuidString: String(root.lastPathComponent.dropFirst("OpenCommander-CrossCopyCrash-".count))) != nil,
              (try root.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else { throw CrossCopyCrashFailure(reason: "Unsafe fixture") }
        let spec = try JSONDecoder().decode(Spec.self, from: Data(contentsOf: root.appendingPathComponent("Spec.json")))
        guard ["download-frozen", "copy-published", "source-retained"].contains(spec.phase), spec.source.kind == "drive", spec.target.kind == "dropbox", spec.source.root.isEmpty, spec.target.root.isEmpty,
              spec.source.configPath == root.appendingPathComponent("Source/NOT-A-REAL-CONFIG").path,
              spec.target.configPath == root.appendingPathComponent("Target/NOT-A-REAL-CONFIG").path else { throw CrossCopyCrashFailure(reason: "Unexpected fixture profiles") }
        let source = try Backend(root.appendingPathComponent("Source"), profile: spec.source)
        let target = try Backend(root.appendingPathComponent("Target"), profile: spec.target)
        let factory = CommanderTransferClientFactory(clouds: { [spec.source, spec.target] }, remotes: { [] }, nativeID: { "" }, cloudBrowser: { profile in
            profile.id == spec.source.id ? source.client() : target.client()
        })
        var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("Cross")
        let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations, crossCheckpoint: checkpoint)
        return (source, target, adapter, roots, spec)
    }
    static func child(_ root: URL) async throws {
        var killPoint = ""
        var sourceVerificationStarted = false
        var latestProgress: CloudTransferQueue.Progress?
        let (_, _, adapter, roots, spec) = try context(root, checkpoint: { point in
            if point == "source-verifying" { sourceVerificationStarted = true }
            if point == killPoint {
                if point == "source-retained" {
                    guard let latestProgress, latestProgress.phase == .verifying,
                          let total = latestProgress.total, total > 0,
                          latestProgress.bytes == total, latestProgress.files == 0,
                          latestProgress.fileTotal == 1 else { fatalError("Retained move lost verification phase or staged byte count") }
                }
                do { try Data(point.utf8).write(to: root.appendingPathComponent("Reached.txt"), options: .atomic) }
                catch { fatalError("Cannot record owned checkpoint") }
                kill(getpid(), SIGKILL)
            }
        })
        killPoint = spec.phase
        let jobs = try PendingCrossCloudMove.pending(root: roots.crossMoves)
        guard jobs.count == 1, let job = jobs.first, job.id == spec.checkpoint, (spec.phase == "source-retained" ? job.copyOnly != true : job.copyOnly == true) else { throw CrossCopyCrashFailure(reason: "Missing prepared copy") }
        let queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), validateBindings: adapter.validateBindings,
            execute: { request, report in
                try await adapter.execute(request) { value in
                    if sourceVerificationStarted && value.phase != .verifying { fatalError("Provider callback changed move verification phase") }
                    latestProgress = value
                    report(value)
                }
            })
        guard queue.snapshot().isEmpty else { throw CrossCopyCrashFailure(reason: "Child fixture already used") }
        _ = try queue.enqueue(await adapter.request(.crossMove(job)))
        for _ in 0..<1500 { try await Task.sleep(nanoseconds: 10_000_000) }
        throw CrossCopyCrashFailure(reason: "Kill checkpoint not reached")
    }
    static func repeatSelectedTransfer() async throws {
        let fm = FileManager.default
        func require(_ condition: @autoclosure () throws -> Bool, _ reason: String) throws {
            if try !condition() { throw CrossCopyCrashFailure(reason: reason) }
        }
        for move in [false, true] {
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-CrossRepeat-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: root) }
            let source = try Backend(root.appendingPathComponent("Source"))
            let target = try Backend(root.appendingPathComponent("Target"), kind: "dropbox")
            let folder = target.root.appendingPathComponent("Ziel")
            let otherFolder = target.root.appendingPathComponent("Anderes Ziel")
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            try fm.createDirectory(at: otherFolder, withIntermediateDirectories: false)
            let name = "Prüfung.txt", alternative = "Prüfung (2).txt"
            let payload = Data("Exact cross-provider payload".utf8), previous = Data("Prior target bytes".utf8)
            let original = source.root.appendingPathComponent(name), existing = folder.appendingPathComponent(name)
            try payload.write(to: original)
            try Data("A separate selection".utf8).write(to: source.root.appendingPathComponent("Andere.txt"))
            try previous.write(to: existing)
            let origin = source.client(), destination = target.client()
            let items = try await origin.children(of: nil), folders = try await destination.children(of: nil)
            guard let item = items.first(where: { $0.name == name }),
                  let different = items.first(where: { $0.id != item.id }),
                  let parent = folders.first(where: { $0.name == "Ziel" }),
                  let otherParent = folders.first(where: { $0.name != "Ziel" }),
                  let old = try await destination.children(of: parent.id).first else {
                throw CrossCopyCrashFailure(reason: "Missing cloud fixture")
            }
            let factory = CommanderTransferClientFactory(clouds: { [source.profile, target.profile] }, remotes: { [] }, nativeID: { "" },
                cloudBrowser: { $0.id == source.profile.id ? source.client() : target.client() })
            var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("Cross")
            let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
            let output = move ? name : alternative
            let plan = try await PendingCrossCloudMove.prepare(item, source: origin, target: destination, parent: parent.id, name: output,
                sourceLocation: "OwnedSource:/" + name, destinationLocation: "OwnedTarget:/Ziel/" + output,
                replacing: move ? old : nil, move: move, root: roots.crossMoves)
            let history = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
            var blocked = true
            func open() throws -> CommanderCloudTransferSession {
                try CommanderCloudTransferSession(directory: root.appendingPathComponent("Queue"), checkpoints: adapter, peerConflict: { _ in blocked }) {
                    id, operations in _ = try history.acceptCloud(id: id, operations: operations)
                }
            }
            var first: CommanderCloudTransferSession? = try open()
            let id = try await first!.admit(.crossMove(plan))
            try first!.queue.control(id, .pause)
            try require(first!.queue.snapshot().first?.state == .paused, "First cloud queue did not pause")
            first = nil
            let resumed = try open()
            RemoteFileClient.resetPathRegistryForTest(profileID: source.profile.id)
            RemoteFileClient.resetPathRegistryForTest(profileID: target.profile.id)
            let reopenedSource = source.client(), reopenedTarget = target.client()
            let reopenedItems = try await reopenedSource.children(of: nil)
            let reopenedFolders = try await reopenedTarget.children(of: nil)
            guard let selected = reopenedItems.first(where: { $0.name == name }),
                  let other = reopenedItems.first(where: { $0.name == different.name }),
                  let selectedFolder = reopenedFolders.first(where: { $0.name == parent.name }),
                  let otherTarget = reopenedFolders.first(where: { $0.name == otherParent.name }) else {
                throw CrossCopyCrashFailure(reason: "Missing reopened cross-provider fixture")
            }
            try require(item.id != selected.id && parent.id != selectedFolder.id &&
                        item.providerID != nil && item.providerID == selected.providerID,
                        "Reopen did not rebuild the temporary browser IDs")
            var substitute = selected
            substitute.providerID = "substituted-object"
            let sourceBinding = CloudTransferQueue.Binding(endpoint: origin.clientID, account: try await origin.accountIdentity())
            let targetBinding = CloudTransferQueue.Binding(endpoint: destination.clientID, account: try await destination.accountIdentity())
            func repeatTransfer(_ selection: [OneDriveItem], from: CloudTransferQueue.Binding? = nil,
                                to: CloudTransferQueue.Binding? = nil, into: String? = nil, moving: Bool? = nil) async throws -> UUID? {
                try await resumed.continueCrossTransfers(selection, source: from ?? sourceBinding, target: to ?? targetBinding,
                    sourceClient: reopenedSource, client: reopenedTarget, parent: into ?? selectedFolder.id, move: moving ?? move)
            }
            let wrongSource = try await repeatTransfer([other])
            let replacedSource = try await repeatTransfer([substitute])
            let mixed = try await repeatTransfer([selected, other])
            let wrongTarget = try await repeatTransfer([selected], into: otherTarget.id)
            let wrongMode = try await repeatTransfer([selected], moving: !move)
            let wrongAccount = try await repeatTransfer([selected], from: .init(endpoint: sourceBinding.endpoint, account: "another-source-account"))
            let wrongTargetAccount = try await repeatTransfer([selected], to: .init(endpoint: targetBinding.endpoint, account: "another-target-account"))
            try require([wrongSource, replacedSource, mixed, wrongTarget, wrongMode, wrongAccount, wrongTargetAccount].allSatisfy { $0 == nil } &&
                        resumed.queue.snapshot().first?.state == .paused, "A different intent changed the paused transfer")
            let again = try await repeatTransfer([selected])
            let queued = try await repeatTransfer([selected])
            try require(again == id && queued == id && resumed.queue.snapshot().count == 1 &&
                        source.mutations.isEmpty && target.mutations.isEmpty, "Repeating the original intent duplicated or prematurely started the job")
            blocked = false
            resumed.refresh()
            for _ in 0..<1000 {
                if resumed.queue.snapshot()[0].historyCommitted == true || resumed.queue.snapshot()[0].state == .failed { break }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            let completed = resumed.queue.snapshot()[0]
            try require(completed.id == id && completed.state == .completed && completed.historyCommitted == true,
                        "Original transfer did not complete: " + (completed.failure?.message ?? completed.state.rawValue))
            try require(try Data(contentsOf: folder.appendingPathComponent(output)) == payload && history.hasCloudCommit(id) &&
                        history.snapshot().history.count == 1, "Saved target choice or unique History receipt was lost")
            try require(try move ? !fm.fileExists(atPath: original.path) :
                Data(contentsOf: original) == payload && Data(contentsOf: existing) == previous, "Unexpected source or prior target change")
            guard case .cloud(let record) = try history.snapshot().history[0], let undo = record.undo else {
                throw CrossCopyCrashFailure(reason: "Missing Undo for resumed job")
            }
            let fresh = try await repeatTransfer([selected])
            try require(fresh == nil, "Completed transfer was reused")
            _ = try await PersistentOnlineUndo.undo(undo, client: destination, sourceClient: origin)
            try require(try Data(contentsOf: original) == payload && Data(contentsOf: existing) == previous &&
                        (move || !fm.fileExists(atPath: folder.appendingPathComponent(alternative).path)), "Undo did not restore the original source and target")
            print("PASS repeated cross-provider \(move ? "move/replacement" : "copy/keep both"): original queue ID after reopen, exact bytes, one History receipt, Undo")
        }
    }

    static func run() async throws {
        try await repeatSelectedTransfer()
        try await reservationOverlap()
        try await providerIdentity()
        try await fileCancellation()
        try await pauseBeforeSourceRetention()
        try await nativeFileCancellation()
        try await localCloudCancellation()
        try await NativeLocalCancelQA.run()
        func require(_ condition: @autoclosure () throws -> Bool, _ reason: String) throws {
            if try !condition() { throw CrossCopyCrashFailure(reason: reason) }
        }
        let fm = FileManager.default
        for phase in ["download-frozen", "copy-published", "source-retained"] {
        for replace in [false, true] {
            let moving = phase == "source-retained"
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-CrossCopyCrash-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let source = try Backend(root.appendingPathComponent("Source")), target = try Backend(root.appendingPathComponent("Target"), kind: "dropbox")
            let name = "Copy.txt", original = Data("frozen source before actual process kill".utf8), later = Data("edited source after actual process kill".utf8), previous = Data("previous target content".utf8)
            try original.write(to: source.root.appendingPathComponent(name))
            if replace { try previous.write(to: target.root.appendingPathComponent(name)) }
            let sourceClient = source.client(), targetClient = target.client()
            let item = try await sourceClient.children(of: nil).first { $0.name == name }!
            let old = try await targetClient.children(of: nil).first { $0.name == name }
            let job = try await PendingCrossCloudMove.prepare(item, source: sourceClient, target: targetClient, parent: nil, name: name,
                sourceLocation: "OwnedSource:/" + name, destinationLocation: "OwnedTarget:/" + name, replacing: old, move: moving, root: root.appendingPathComponent("Cross"))
            try JSONEncoder().encode(Spec(source: source.profile, target: target.profile, checkpoint: job.id, phase: phase)).write(to: root.appendingPathComponent("Spec.json"))
            let process = Process(); process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); process.arguments = ["--cross-copy-child", root.path]
            let log = root.appendingPathComponent("child.log"); fm.createFile(atPath: log.path, contents: nil)
            let output = try FileHandle(forWritingTo: log); process.standardOutput = output; process.standardError = output
            try process.run(); process.waitUntilExit(); try output.close()
            try require(process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL && Data(contentsOf: root.appendingPathComponent("Reached.txt")) == Data(phase.utf8), "Expected owned child SIGKILL was not observed")
            if phase == "copy-published" { try fm.removeItem(at: source.root.appendingPathComponent(name)) }
            else if !moving { try later.write(to: source.root.appendingPathComponent(name)) }
            func sourcePreserved(_ backend: Backend) throws -> Bool {
                let url = backend.root.appendingPathComponent(name)
                if phase == "copy-published" || moving { return !fm.fileExists(atPath: url.path) }
                return try Data(contentsOf: url) == later
            }
            let (freshSource, freshTarget, adapter, roots, _) = try context(root)
            var resumedProgress: [CloudTransferQueue.Progress] = []
            let queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), validateBindings: adapter.validateBindings,
                execute: { request, report in
                    try await adapter.execute(request) { value in
                        if moving { resumedProgress.append(value) }
                        report(value)
                    }
                })
            try require(queue.snapshot().count == 1 && queue.snapshot()[0].state == .paused && queue.snapshot()[0].request.checkpoint == job.id && queue.snapshot()[0].request.kind == (moving ? .crossMove : .crossCopy), "Killed copy did not reopen as same paused job")
            let id = queue.snapshot()[0].id
            if phase == "download-frozen" {
            let stage = PendingCrossCloudMove.folder(job, root: roots.crossMoves).appendingPathComponent("stage")
            let savedStage = stage.deletingLastPathComponent().appendingPathComponent("stage-original")
            let unrelated = root.appendingPathComponent("Unrelated")
            try fm.createDirectory(at: unrelated, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try fm.moveItem(at: stage, to: savedStage)
            try fm.createSymbolicLink(at: stage, withDestinationURL: unrelated)
            try queue.resume(id)
            for _ in 0..<1500 {
                if [.completed, .failed].contains(queue.snapshot()[0].state) { break }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            try require(queue.snapshot()[0].state == .failed && (try queue.result(id)) == nil && freshTarget.mutations.isEmpty &&
                fm.contentsOfDirectory(atPath: unrelated.path).isEmpty && sourcePreserved(freshSource),
                "Redirected private stage wrote outside its owned directory or mutated provider/source")
            try fm.removeItem(at: stage); try fm.moveItem(at: savedStage, to: stage)
            }
            try queue.resume(id)
            for _ in 0..<1500 {
                if [.completed, .failed].contains(queue.snapshot()[0].state) { break }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            try require(queue.snapshot()[0].state == .completed && Data(contentsOf: freshTarget.root.appendingPathComponent(name)) == original && sourcePreserved(freshSource), "Killed copy failed to resume exact frozen bytes while preserving edited source")
            if phase == "copy-published" || moving {
                try require(freshSource.mutations.isEmpty && freshTarget.mutations.isEmpty, "Completed target publication was replayed after process restart")
            }
            if moving {
                try require(!resumedProgress.isEmpty && resumedProgress.allSatisfy {
                    $0.phase == .verifying && $0.bytes == Int64(original.count) && $0.total == Int64(original.count)
                }, "Resume reset the phase or copied bytes of a published move")
            }
            guard case .cloud(let record) = try queue.result(id)!.operations[0], let undo = record.undo else { throw CrossCopyCrashFailure(reason: "Copy Undo missing") }
            try require((moving ? undo.sourceRestore != nil : undo.sourceRestore == nil) && (undo.previous != nil) == replace, "Historical copy owns source restoration or lost previous target")
            let history = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
            try await adapter.commitCompleted(queue, id: id) { key, operations in _ = try history.acceptCloud(id: key, operations: operations) }
            try require(try history.snapshot().history.count == 1 && !fm.fileExists(atPath: PendingCrossCloudMove.folder(job, root: roots.crossMoves).path), "History acknowledgement or cleanup incorrect")
            _ = try await PersistentOnlineUndo.undo(undo, client: freshTarget.client(), sourceClient: freshSource.client())
            let sourceAfterUndo: Bool
            if moving { sourceAfterUndo = try Data(contentsOf: freshSource.root.appendingPathComponent(name)) == original }
            else { sourceAfterUndo = try sourcePreserved(freshSource) }
            try require(sourceAfterUndo && (replace ? Data(contentsOf: freshTarget.root.appendingPathComponent(name)) == previous : !fm.fileExists(atPath: freshTarget.root.appendingPathComponent(name).path)), "Historical copy Undo changed edited source or lost previous target")
            print("PASS actual child SIGKILL at \(phase), \(replace ? "replacing" : "new") \(moving ? "move" : "copy"): same paused job, later source edit/removal preserved, original bytes published, one History record, verified Undo; own fixture \(root.path)")
        }
        }
        print("PASS CROSS_COPY_CRASH_TOTAL 6; actual owned subprocess kills, synthetic filesystem providers, no real accounts or personal files")
    }

    private static func reservationOverlap() async throws {
        for sameEndpoint in [false, true] {
            let source = "cloud:source"
            let target = sameEndpoint ? source : "cloud:target"
            let job = PendingCrossCloudMove.Job(id: UUID(), sourceEndpoint: source, sourceAccount: "source-account",
                sourceID: "file", sourcePath: "/Incoming/File.txt", sourceName: "File.txt", version: [:],
                endpoint: target, account: sameEndpoint ? "source-account" : "target-account", parent: "target-folder",
                parentPath: "/Outgoing", name: "File.txt", sourceLocation: "From", destinationLocation: "To")
            var started = [String]()
            let adapter = CloudTransferCheckpoints(client: { _ in throw CrossCopyCrashFailure(reason: "Unexpected client") },
                reservation: { binding, path, writing in
                    let path = path ?? ""
                    started.append(path)
                    if path == "/Incoming", !sameEndpoint {
                        for _ in 0..<100 {
                            if started.contains("/Outgoing") { break }
                            try await Task.sleep(nanoseconds: 10_000_000)
                        }
                        guard started.contains("/Outgoing") else {
                            throw CrossCopyCrashFailure(reason: "Target resolution waited for the source")
                        }
                    }
                    return [.init(namespace: binding.endpoint, components: path.split(separator: "/").map(String.init),
                                  writing: writing, parentProviderID: path, directoryProviderID: path)]
                })
            let request = try await adapter.request(.crossMove(job))
            let paths = ["/Incoming", "/Incoming/File.txt", "/Outgoing", "/Outgoing/File.txt"]
            guard request.bindings.map(\.endpoint) == (sameEndpoint ? [source] : [source, target]),
                  request.remote.map(\.parentProviderID) == paths.map(Optional.some),
                  request.remote.map(\.directoryProviderID) == [paths[0], paths[1], paths[2], nil],
                  request.remote.allSatisfy(\.writing), Set(started) == Set(paths), started.count == paths.count,
                  !sameEndpoint || started == paths else {
                throw CrossCopyCrashFailure(reason: "Reservation overlap changed the saved request or single-endpoint order")
            }
        }
        print("PASS independent cloud reservations overlap without changing the saved claim order or single-endpoint serialization")
    }
    static func providerIdentity() async throws {
        func require(_ condition: @autoclosure () throws -> Bool, _ reason: String) throws {
            if try !condition() { throw CrossCopyCrashFailure(reason: reason) }
        }
        for mode in ["copy-current", "replace-before-resume", "replace-current", "replace-previous", "replace-replay", "move-replacement-replay", "replace-process-loss"] {
            let fm = FileManager.default, root = URL(fileURLWithPath: "/private/tmp/OpenCommander-ProviderUndoIdentity-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let source = try Backend(root.appendingPathComponent("Source"), kind: "drive"), target = try Backend(root.appendingPathComponent("Target"), kind: "dropbox")
            let name = "Owned.txt", bytes = Data("generated copied file Grüße".utf8), old = Data("generated previous version".utf8)
            try bytes.write(to: source.root.appendingPathComponent(name))
            let replacing = mode != "copy-current", moving = mode == "move-replacement-replay"
            if replacing { try old.write(to: target.root.appendingPathComponent(name)) }
            let origin = source.client(), destination = target.client()
            let item = try await origin.children(of: nil).first { $0.name == name }!
            let previous = replacing ? try await destination.children(of: nil).first { $0.name == name } : nil
            let jobs = root.appendingPathComponent("Cross")
            let job = try await PendingCrossCloudMove.prepare(item, source: origin, target: destination, parent: nil, name: name,
                sourceLocation: "OwnedSource:/" + name, destinationLocation: "OwnedTarget:/" + name, replacing: previous, move: moving, root: jobs)
            if mode == "replace-before-resume" {
                let planned = target.root.appendingPathComponent(name), held = root.appendingPathComponent("HeldPlannedOriginal")
                try fm.moveItem(at: planned, to: held); try fm.copyItem(at: held, to: planned)
                var refused = false
                do { _ = try await PendingCrossCloudMove.resume(job, source: source.client(), target: target.client(), root: jobs) } catch { refused = true }
                try require(refused && target.mutations.isEmpty && source.mutations.isEmpty, "Same-byte foreign planned replacement inherited old provider identity")
                try fm.removeItem(at: planned); try fm.moveItem(at: held, to: planned)
            }
            let result = try await PendingCrossCloudMove.resume(job, source: origin, target: destination, root: jobs)
            do {
                let history = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
                _ = try history.acceptCloud(id: job.id, operations: [.cloud(record: .init(action: moving ? "Move" : "Copy", source: job.sourceLocation, destination: job.destinationLocation, undo: result))])
            }
            try PendingCrossCloudMove.finish(job, root: jobs)
            let history = try CommanderHistoryStore(directory: root.appendingPathComponent("History")).snapshot()
            guard case .cloud(let record) = history.history[0], let undo = record.undo else { throw CloudConnection.failure("cloud_invalid") }
            if mode == "copy-current" {
                var legacyObject = undo.current; legacyObject.providerID = nil
                let legacy = CloudUndoPayload(endpoint: undo.endpoint, account: undo.account, kind: undo.kind, current: legacyObject)
                let decoded = try JSONDecoder().decode(CloudUndoPayload.self, from: JSONEncoder().encode(legacy))
                try decoded.validate() // Old History is readable, never silently upgraded.
                let writes = target.mutations.count
                var failure: HistoryFailure?
                do { _ = try await PersistentOnlineUndo.undo(decoded, client: target.client()) } catch { failure = HistoryFailure(error) }
                try require(failure?.providerKey == "cloud_undo_unavailable" && target.mutations.count == writes,
                    "Legacy History inferred missing provider ownership or issued writes")
                let language = L10n.currentLanguage
                do {
                    defer { L10n.currentLanguage = language }
                    L10n.currentLanguage = "de"
                    try require(failure?.message == L10n.get("history_undo_unavailable"), "Legacy refusal lost German localization")
                    L10n.currentLanguage = "en"
                    try require(failure?.message == L10n.get("history_undo_unavailable"), "Legacy refusal froze the previous language")
                }
            }
            if mode == "replace-process-loss" {
                try CommanderPrivateStore(root.appendingPathComponent("Handoff")).write(JSONEncoder().encode(Spec(source: source.profile, target: target.profile, checkpoint: job.id, phase: "undo-completed")), name: "context.json", maximum: 8192)
                let process = Process(); process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); process.arguments = ["--provider-undo-child", root.path]
                try process.run()
                for _ in 0..<1200 { if !process.isRunning { break }; try await Task.sleep(nanoseconds: 100_000_000) }
                if process.isRunning { kill(process.processIdentifier, SIGKILL); process.waitUntilExit(); throw CrossCopyCrashFailure(reason: "Provider Undo child timed out") }
                process.waitUntilExit()
                let marker = try CommanderPrivateStore(root.appendingPathComponent("Handoff")).read("undo-completed.txt", maximum: 64)
                try require(process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL && marker == Data("undo-completed".utf8), "Provider Undo child missed exact committed completion boundary")
                try require(try Data(contentsOf: target.root.appendingPathComponent(name)) == old, "Child did not restore exact old provider file")
            } else if moving || mode == "replace-replay" {
                _ = try await PersistentOnlineUndo.undo(undo, client: target.client(), sourceClient: source.client())
            }
            let changed: URL
            if mode == "replace-previous", let path = undo.previous?.path { changed = target.root.appendingPathComponent(String(path.drop(while: { $0 == "/" }))) }
            else { changed = target.root.appendingPathComponent(name) }
            let held = root.appendingPathComponent("HeldOriginal")
            try fm.moveItem(at: changed, to: held); try fm.copyItem(at: held, to: changed)
            let originalID = try fm.attributesOfItem(atPath: held.path)[.systemFileNumber] as? NSNumber
            let foreignID = try fm.attributesOfItem(atPath: changed.path)[.systemFileNumber] as? NSNumber
            try require(originalID != foreignID, "Substitution did not create a new provider object")
            let writes = target.mutations.count, sourceWrites = source.mutations.count
            var refused = false
            do { _ = try await PersistentOnlineUndo.undo(undo, client: target.client(), sourceClient: source.client()) } catch { refused = true }
            try require(refused && target.mutations.count == writes && source.mutations.count == sourceWrites,
                "Same-byte foreign provider file authorized persisted Undo: " + mode)
            try fm.removeItem(at: changed); try fm.moveItem(at: held, to: changed)
            _ = try await PersistentOnlineUndo.undo(undo, client: target.client(), sourceClient: source.client())
            try require(try Data(contentsOf: source.root.appendingPathComponent(name)) == bytes, "Provider Undo lost original source")
            if replacing { try require(try Data(contentsOf: target.root.appendingPathComponent(name)) == old, "Provider Undo lost original previous target") }
            else { try require(!fm.fileExists(atPath: target.root.appendingPathComponent(name).path), "Copy Undo did not retire its own original upload") }
            print("PASS persisted provider file identity \(mode): independent History, same-byte substitution refused before writes, generated original restored, normal Undo succeeds; own fixture \(root.path)")
        }
    }
    static func fileCancellation() async throws {
        try await publishedFileCancellation()
        let fm = FileManager.default
        for replacing in [false, true] {
        for mode in ["upload", "retained", "foreign-retained", "legacy-retained"] {
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-FileMoveCancel-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let source = try Backend(root.appendingPathComponent("Source")), target = try Backend(root.appendingPathComponent("Target"), kind: "dropbox")
            let name = "Owned.txt", bytes = Data("exact owned source for late file cancellation".utf8), previous = Data("previous target".utf8)
            let original = source.root.appendingPathComponent(name)
            try bytes.write(to: original)
            if replacing { try previous.write(to: target.root.appendingPathComponent(name)) }
            let sourceClient = source.client(), targetClient = target.client()
            let item = try await sourceClient.children(of: nil).first { $0.name == name }!
            let old = try await targetClient.children(of: nil).first { $0.name == name }
            var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("Cross")
            var job = try await PendingCrossCloudMove.prepare(item, source: sourceClient, target: targetClient,
                parent: nil, name: name, sourceLocation: "OwnedSource:/" + name, destinationLocation: "OwnedTarget:/" + name,
                replacing: old, root: roots.crossMoves)
            if mode == "legacy-retained" {
                job.providerSource = nil
                try CommanderPrivateStore(PendingCrossCloudMove.folder(job, root: roots.crossMoves))
                    .write(JSONEncoder().encode(job), name: "job.json", maximum: 32 * 1024 * 1024)
            }
            let factory = CommanderTransferClientFactory(clouds: { [source.profile, target.profile] }, remotes: { [] }, nativeID: { "" }, cloudBrowser: { $0.id == source.profile.id ? source.client() : target.client() })
            let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
            let request = try await adapter.request(.crossMove(job))
            if mode == "upload" { target.held = true; target.heldOperation = "upload" }
            else { source.held = true; source.heldOperation = "rename" }
            var queue: CloudTransferQueue? = try .init(directory: root.appendingPathComponent("Queue"),
                reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
            let id = try queue!.enqueue(request)
            try await NativeTreeReplacementQA.wait { !source.callbacks.isEmpty || !target.callbacks.isEmpty || queue!.snapshot()[0].state == .failed }
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state != .failed, "File Cancel failed before selected boundary")
            var retained: URL?
            let held = root.appendingPathComponent("HeldOwnedRetainedFile")
            if mode != "upload" {
                let saved = try PendingOnlineMove.pending(root: PendingCrossCloudMove.folder(job, root: roots.crossMoves).appendingPathComponent("move"))
                try NativeTreeReplacementQA.require(saved.count == 1 && !fm.fileExists(atPath: original.path), "File Cancel missed committed source retention")
                retained = source.root.appendingPathComponent(saved[0].recoveryName)
                if mode == "foreign-retained" { try fm.moveItem(at: retained!, to: held); try fm.copyItem(at: held, to: retained!) }
            }
            let writes = source.mutations.count + target.mutations.count
            try queue!.control(id, .cancel)
            try await NativeTreeReplacementQA.wait { ![.running, .queued].contains(queue!.snapshot()[0].state) }
            source.held = false; target.held = false
            try NativeTreeReplacementQA.require(source.mutations.count + target.mutations.count == writes,
                "Cancel reconciliation performed a provider mutation")
            if mode == "legacy-retained" {
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && queue!.snapshot()[0].cancellationRecoveryRequired == true &&
                    queue!.snapshot()[0].holdsReservation && !queue!.snapshot()[0].canForget && (try queue!.result(id)) == nil,
                    "Legacy file without original ownership proof discarded unresolved cancellation recovery")
                print("PASS legacy cross-provider file Cancel retains failed recovery and reservations without inferring original ownership; replacing=\(replacing); own fixture \(root.path)")
                continue
            }
            if mode == "upload" {
                let expected: CloudTransferQueue.State = replacing ? .failed : .cancelled
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == expected && (try queue!.result(id)) == nil && Data(contentsOf: original) == bytes,
                    "Early file Cancel retired source or fabricated completion")
                if replacing {
                    let backup = try fm.contentsOfDirectory(at: target.root, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix(".OpenCommander-Replaced-") }
                    try NativeTreeReplacementQA.require(queue!.snapshot()[0].holdsReservation && !queue!.snapshot()[0].canForget &&
                        backup.map { try Data(contentsOf: $0) } == previous, "Incomplete replacement lost its recovery backup or reservation")
                }
                print("PASS cross-provider file Cancel before publication preserves source and no receipt; replacing=\(replacing); own fixture \(root.path)")
                continue
            }
            if mode == "foreign-retained" {
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && queue!.snapshot()[0].cancellationRecoveryRequired == true &&
                    queue!.snapshot()[0].holdsReservation && !queue!.snapshot()[0].canForget && (try queue!.result(id)) == nil,
                    "Foreign retained file lost cancellation recovery ownership")
                queue = nil
                let reads = source.listRequests + target.listRequests
                queue = try .init(directory: root.appendingPathComponent("Queue"), reconcileCancellation: adapter.reconcileCancellation,
                    validateBindings: adapter.validateBindings, execute: adapter.execute)
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].cancellationRecoveryRequired == true && source.listRequests + target.listRequests == reads,
                    "File cancellation recovery auto-ran or lost durable marker")
                try fm.removeItem(at: retained!); try fm.moveItem(at: held, to: retained!)
                try queue!.resume(id)
                try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
            }
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed && source.mutations.count + target.mutations.count == writes,
                "Late file Cancel discarded completed move or repeated mutation")
            guard case .cloud(let record) = try queue!.result(id)?.operations.first, let undo = record.undo else { throw CloudConnection.failure("cloud_invalid") }
            try await adapter.commitCompleted(queue!, id: id) { _, _ in }
            _ = try await PersistentOnlineUndo.undo(undo, client: target.client(), sourceClient: source.client())
            try NativeTreeReplacementQA.require(try Data(contentsOf: original) == bytes &&
                (replacing ? Data(contentsOf: target.root.appendingPathComponent(name)) == previous : !fm.fileExists(atPath: target.root.appendingPathComponent(name).path)),
                "File Cancel lost two-sided Undo")
            print("PASS cross-provider file Cancel \(mode) preserves read-only reconciliation, durable ownership and exact two-sided Undo; replacing=\(replacing); own fixture \(root.path)")
        }
        }
    }
    private static func pauseBeforeSourceRetention() async throws {
        let fm = FileManager.default
        for replacing in [false, true] {
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-CrossMovePause-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let source = try Backend(root.appendingPathComponent("Source"))
            let target = try Backend(root.appendingPathComponent("Target"), kind: "dropbox")
            let name = "Pause.txt", bytes = Data("owned verified cross-cloud source".utf8)
            let original = source.root.appendingPathComponent(name), final = target.root.appendingPathComponent(name)
            let previous = Data("owned previous destination".utf8)
            try bytes.write(to: original)
            if replacing { try previous.write(to: final) }
            let sourceClient = source.client(), targetClient = target.client()
            let item = try await sourceClient.children(of: nil).first { $0.name == name }!
            let old = try await targetClient.children(of: nil).first { $0.name == name }
            var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("Cross")
            let job = try await PendingCrossCloudMove.prepare(item, source: sourceClient, target: targetClient,
                parent: nil, name: name, sourceLocation: "OwnedSource:/" + name, destinationLocation: "OwnedTarget:/" + name,
                replacing: old, move: true, root: roots.crossMoves)
            let factory = CommanderTransferClientFactory(clouds: { [source.profile, target.profile] }, remotes: { [] }, nativeID: { "" },
                cloudBrowser: { $0.id == source.profile.id ? source.client() : target.client() })
            let directory = root.appendingPathComponent("Queue")
            var queue: CloudTransferQueue?
            var pausedAtCheckpoint = false
            let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations,
                crossCheckpoint: { point in
                    guard point == "source-verifying", !pausedAtCheckpoint else { return }
                    pausedAtCheckpoint = true
                    do { try queue!.pauseAll() } catch { fatalError("Could not pause owned transfer: \(error)") }
                })
            queue = try .init(directory: directory, reconcileCancellation: adapter.reconcileCancellation,
                              validateBindings: adapter.validateBindings, execute: adapter.execute)
            let id = try queue!.enqueue(await adapter.request(.crossMove(job)))
            try await NativeTreeReplacementQA.wait { ![.queued, .running].contains(queue!.snapshot()[0].state) }
            try NativeTreeReplacementQA.require(pausedAtCheckpoint && queue!.snapshot()[0].state == .paused &&
                (try queue!.result(id)) == nil && Data(contentsOf: original) == bytes && Data(contentsOf: final) == bytes &&
                source.mutations.isEmpty, "Pause after target publication retired the source or reported success")
            let targetWrites = target.mutations
            queue = nil
            queue = try .init(directory: directory, reconcileCancellation: adapter.reconcileCancellation,
                              validateBindings: adapter.validateBindings, execute: adapter.execute)
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].id == id && queue!.snapshot()[0].state == .paused,
                "Cross-cloud transfer did not reopen under the original paused ID")
            try queue!.resume(id)
            try await NativeTreeReplacementQA.wait { ![.queued, .running].contains(queue!.snapshot()[0].state) }
            let sourceRetention = "rename:" + name + "->"
            let sourceBackup = "copy:" + name + "->.OpenCommander-Recovery-"
            let sourceRenames = source.mutations.filter { $0.hasPrefix(sourceRetention) }
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed && !fm.fileExists(atPath: original.path) &&
                target.mutations == targetWrites && sourceRenames.count == 1 &&
                source.mutations.allSatisfy { $0.hasPrefix(sourceRetention) || $0.hasPrefix(sourceBackup) } &&
                (try Data(contentsOf: final)) == bytes,
                "Cross-cloud retry did not retain the source exactly once. Source operations: \(source.mutations). Target before: \(targetWrites); after: \(target.mutations).")
            guard case .cloud(let record) = try queue!.result(id)?.operations.first, let undo = record.undo else {
                throw CrossCopyCrashFailure(reason: "Missing completed move receipt")
            }
            try await adapter.commitCompleted(queue!, id: id) { _, _ in }
            _ = try await PersistentOnlineUndo.undo(undo, client: target.client(), sourceClient: source.client())
            try NativeTreeReplacementQA.require(try Data(contentsOf: original) == bytes &&
                (replacing ? Data(contentsOf: final) == previous : !fm.fileExists(atPath: final.path)),
                "Cross-cloud Undo did not restore the source and target state")
            print("PASS cross-cloud Pause after publication: cold same-job Resume, no target replay and exact Undo; replacing=\(replacing)")
        }
    }
    private static func publishedFileCancellation() async throws {
        let fm = FileManager.default
        for replacing in [false, true] {
        for mode in ["copy", "move", "foreign"] {
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-FileMoveCancel-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let source = try Backend(root.appendingPathComponent("Source")), target = try Backend(root.appendingPathComponent("Target"), kind: "dropbox")
            let name = "Published.txt", bytes = Data("owned publication before acknowledgement".utf8)
            let original = source.root.appendingPathComponent(name), final = target.root.appendingPathComponent(name)
            try bytes.write(to: original)
            let previous = Data("previous target before cancellation".utf8)
            if replacing { try previous.write(to: final) }
            let sourceClient = source.client(), targetClient = target.client()
            let item = try await sourceClient.children(of: nil).first { $0.name == name }!
            let old = try await targetClient.children(of: nil).first { $0.name == name }
            var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("Cross")
            let job = try await PendingCrossCloudMove.prepare(item, source: sourceClient, target: targetClient,
                parent: nil, name: name, sourceLocation: "OwnedSource:/" + name, destinationLocation: "OwnedTarget:/" + name,
                replacing: old, move: mode == "move", root: roots.crossMoves)
            let factory = CommanderTransferClientFactory(clouds: { [source.profile, target.profile] }, remotes: { [] }, nativeID: { "" },
                cloudBrowser: { $0.id == source.profile.id ? source.client() : target.client() })
            let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
            target.heldOperation = "rename"
            target.afterRename = { if fm.fileExists(atPath: final.path) { target.held = true } }
            let queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"),
                reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
            let id = try queue.enqueue(await adapter.request(.crossMove(job)))
            try await NativeTreeReplacementQA.wait { !target.callbacks.isEmpty || queue.snapshot()[0].state == .failed }
            try NativeTreeReplacementQA.require(!target.callbacks.isEmpty && (try Data(contentsOf: final)) == bytes,
                "Fixture missed the committed publication")
            if mode == "foreign" {
                let owned = root.appendingPathComponent("Held-original.txt")
                try fm.moveItem(at: final, to: owned); try fm.copyItem(at: owned, to: final)
            }
            let writes = target.mutations
            try queue.control(id, .cancel)
            try await NativeTreeReplacementQA.wait { ![.queued, .running].contains(queue.snapshot()[0].state) }
            target.held = false; target.afterRename = nil
            try NativeTreeReplacementQA.require(source.mutations.isEmpty && target.mutations == writes && (try Data(contentsOf: original)) == bytes,
                "Cancellation replayed a write or changed the source")
            if mode == "foreign" {
                try NativeTreeReplacementQA.require(queue.snapshot()[0].state == .failed && queue.snapshot()[0].holdsReservation &&
                    (try queue.result(id)) == nil && Data(contentsOf: final) == bytes, "Foreign identical file was accepted as owned")
            } else {
                guard queue.snapshot()[0].state == .completed, case .cloud(let record) = try queue.result(id)?.operations.first,
                      record.actionKey == "copy", let undo = record.undo else { throw CrossCopyCrashFailure(reason: "Missing copy receipt after Cancel") }
                _ = try await PersistentOnlineUndo.undo(undo, client: target.client())
                try NativeTreeReplacementQA.require((replacing ? Data(contentsOf: final) == previous : !fm.fileExists(atPath: final.path)) && Data(contentsOf: original) == bytes,
                    "Recovered copy Undo affected the source or left the target visible")
            }
            print("PASS file publication Cancel \(mode), replacing=\(replacing): original unchanged, exact target ownership and no repeated write; own fixture \(root.path)")
        }
        }
    }
    static func nativeFileCancellation() async throws {
        let fm = FileManager.default
        for replacing in [false, true] {
        for mode in ["upload", "retained", "foreign-retained"] {
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeFileCancel-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let state = GraphQueueState(); GraphQueueProtocol.state = state
            let bytes = Data("native-ID source with exact retained identity".utf8), previous = Data("prior target".utf8), name = "Owned.txt"
            state.nodes["owned-source"] = .init(id: "owned-source", name: name, parent: "b", data: bytes)
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let native = OneDriveClient(clientID: UUID().uuidString, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
            native.nativeUndoDirectory = root.appendingPathComponent("NativeUndo")
            let target = try Backend(root.appendingPathComponent("Target"), kind: "dropbox"), targetClient = target.client()
            if replacing { try previous.write(to: target.root.appendingPathComponent(name)) }
            let old = try await targetClient.children(of: nil).first { $0.name == name }
            var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("Cross")
            let job = try await PendingCrossCloudMove.prepare(native.metadata("owned-source"), source: native, target: targetClient,
                parent: nil, name: name, sourceLocation: "OwnedNative:/" + name, destinationLocation: "OwnedTarget:/" + name, replacing: old, root: roots.crossMoves)
            let factory = CommanderTransferClientFactory(clouds: { [target.profile] }, remotes: { [] }, nativeID: { native.clientID },
                cloudBrowser: { _ in target.client() }, nativeBrowser: { _ in native })
            let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
            let request = try await adapter.request(.crossMove(job))
            if mode == "upload" { target.held = true; target.heldOperation = "upload" }
            else { state.holdSourceRetentionRename = true }
            var queue: CloudTransferQueue? = try .init(directory: root.appendingPathComponent("Queue"),
                reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
            let id = try queue!.enqueue(request)
            try await NativeTreeReplacementQA.wait { state.countHeld() > 0 || !target.callbacks.isEmpty || queue!.snapshot()[0].state == .failed }
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state != .failed, "Native file Cancel failed before boundary: " + String(describing: queue!.snapshot()[0].failure))
            var retained: GraphQueueState.Node?
            if mode != "upload" {
                let saved = try PendingOnlineMove.pending(root: PendingCrossCloudMove.folder(job, root: roots.crossMoves).appendingPathComponent("move"))
                try NativeTreeReplacementQA.require(saved.count == 1 && state.nodes["owned-source"]?.name == saved[0].recoveryName,
                    "Native file Cancel missed committed source retention")
                retained = state.nodes["owned-source"]
                if mode == "foreign-retained" {
                    state.nodes["owned-source"]!.parent = "a"
                    state.nodes["foreign-source"] = .init(id: "foreign-source", name: retained!.name, parent: "b", data: bytes)
                }
            }
            let writes = state.writes.count + target.mutations.count
            try queue!.control(id, .cancel)
            try await NativeTreeReplacementQA.wait { ![.running, .queued].contains(queue!.snapshot()[0].state) }
            state.holdSourceRetentionRename = false; target.held = false
            try NativeTreeReplacementQA.require(state.writes.count + target.mutations.count == writes, "Native file Cancel reconciliation mutated provider")
            if mode == "upload" {
                let expected: CloudTransferQueue.State = replacing ? .failed : .cancelled
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == expected && (try queue!.result(id)) == nil &&
                    state.nodes["owned-source"]?.name == name && state.nodes["owned-source"]?.data == bytes,
                    "Native early Cancel lost visible source or fabricated success")
                if replacing {
                    try NativeTreeReplacementQA.require(queue!.snapshot()[0].holdsReservation && !queue!.snapshot()[0].canForget,
                        "Native-source replacement released an incomplete target")
                }
                print("PASS native-ID file Cancel before publication preserves source and no receipt; replacing=\(replacing); own fixture \(root.path)")
                continue
            }
            if mode == "foreign-retained" {
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && queue!.snapshot()[0].cancellationRecoveryRequired == true &&
                    queue!.snapshot()[0].holdsReservation && !queue!.snapshot()[0].canForget && (try queue!.result(id)) == nil,
                    "Native foreign retained file discarded recovery authority")
                queue = nil
                let reads = state.graphRequests + target.listRequests
                queue = try .init(directory: root.appendingPathComponent("Queue"), reconcileCancellation: adapter.reconcileCancellation,
                    validateBindings: adapter.validateBindings, execute: adapter.execute)
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].cancellationRecoveryRequired == true && state.graphRequests + target.listRequests == reads,
                    "Native unresolved cancellation auto-ran or lost durable marker")
                state.nodes["owned-source"] = retained; state.nodes.removeValue(forKey: "foreign-source")
                try queue!.resume(id)
                try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
            }
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed && state.writes.count + target.mutations.count == writes,
                "Native late file Cancel discarded completed move or repeated mutation")
            guard case .cloud(let record) = try queue!.result(id)?.operations.first, let undo = record.undo else { throw CloudConnection.failure("cloud_invalid") }
            try await adapter.commitCompleted(queue!, id: id) { _, _ in }
            _ = try await PersistentOnlineUndo.undo(undo, client: target.client(), sourceClient: native.independentTransferClient())
            try NativeTreeReplacementQA.require(state.nodes["owned-source"]?.name == name && state.nodes["owned-source"]?.parent == "b" &&
                state.nodes["owned-source"]?.data == bytes &&
                (replacing ? try Data(contentsOf: target.root.appendingPathComponent(name)) == previous : !fm.fileExists(atPath: target.root.appendingPathComponent(name).path)),
                "Native file Cancel lost exact two-sided Undo")
            print("PASS native-ID file Cancel \(mode): native SDK/factory/queue, immutable source identity, read-only reconciliation and exact two-sided Undo; replacing=\(replacing); own fixture \(root.path)")
        }
        }
    }
    static func localCloudCancellation() async throws {
        let fm = FileManager.default
        for replacing in [false, true] {
        let modes = ["upload", "retained", "foreign-retained", "foreign-target", "published", "copy-published"] +
            (replacing ? ["backup"] : ["foreign-published"])
        for mode in modes {
            let published = mode.hasSuffix("published")
            let early = mode == "upload" || mode == "backup"
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-LocalCloudCancel-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let original = root.appendingPathComponent("Owned.txt"), bytes = Data("local original retained before late cloud cancellation".utf8), oldBytes = Data("previous remote target".utf8)
            try bytes.write(to: original)
            let target = try Backend(root.appendingPathComponent("Target"), kind: "dropbox"), client = target.client()
            let final = target.root.appendingPathComponent(original.lastPathComponent)
            if replacing { try oldBytes.write(to: final) }
            var roots = CloudTransferCheckpoints.Roots(); roots.uploads = root.appendingPathComponent("Uploads"); roots.replacements = root.appendingPathComponent("Replacements")
            let checkpoint: CloudTransferCheckpoints.Checkpoint, moves: URL
            var replacement: PendingCloudReplacement.Job?
            if replacing {
                let old = try await client.children(of: nil).first { $0.name == original.lastPathComponent }!
                let job = try await PendingCloudReplacement.prepare(original, sourceLocation: original.path, existing: old, client: client, parent: nil,
                    moveOriginal: mode == "copy-published" ? nil : original,
                    moveDestination: mode == "copy-published" ? nil : "OwnedTarget:/Owned.txt", root: roots.replacements)
                replacement = job
                checkpoint = .replacement(job); moves = PendingCloudReplacement.folder(job, root: roots.replacements).appendingPathComponent("move")
            } else {
                let job = try await PendingCloudUpload.prepare(original, source: original.path, client: client, parent: nil, account: client.accountIdentity(),
                    moveOriginal: mode == "copy-published" ? nil : original,
                    moveDestination: mode == "copy-published" ? nil : "OwnedTarget:/Owned.txt", root: roots.uploads)
                checkpoint = .upload(job); moves = PendingCloudUpload.folder(job, root: roots.uploads).appendingPathComponent("move")
            }
            let factory = CommanderTransferClientFactory(clouds: { [target.profile] }, remotes: { [] }, nativeID: { "" }, cloudBrowser: { _ in target.client() })
            let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
            if mode == "upload" { target.held = true; target.heldOperation = "upload" }
            if mode == "backup" { target.held = true; target.heldOperation = "rename" }
            var blocked = false
            if published && !replacing {
                target.held = true; target.heldOperation = "rename"
                target.afterRename = { blocked = fm.fileExists(atPath: final.path) }
            }
            target.afterList = {
                guard !early, !blocked else { return }
                if published {
                    guard let replacement else { return }
                    let uploads = moves.deletingLastPathComponent().appendingPathComponent("upload")
                    let receipt = PendingCloudUpload.folder(replacement.upload, root: uploads).appendingPathComponent("receipt.json")
                    guard fm.fileExists(atPath: receipt.path) else { return }
                } else {
                    guard let move = try PendingLocalCloudMove.pending(root: moves).first,
                          SafeFileOperations.exists(move.recovery) else { return }
                }
                blocked = true; target.held = true; target.heldOperation = "list"
            }
            let request = try await adapter.request(checkpoint)
            var queue: CloudTransferQueue? = try .init(directory: root.appendingPathComponent("Queue"), reconcileCancellation: adapter.reconcileCancellation,
                validateBindings: adapter.validateBindings, execute: adapter.execute)
            let id = try queue!.enqueue(request)
            try await NativeTreeReplacementQA.wait { !target.callbacks.isEmpty || queue!.snapshot()[0].state == .failed }
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state != .failed, "Local-cloud Cancel failed before boundary")
            let retained = try PendingLocalCloudMove.pending(root: moves).first?.recovery
            if published {
                try NativeTreeReplacementQA.require(blocked && retained == nil && Data(contentsOf: original) == bytes,
                    "Local-cloud Cancel missed the boundary before local retention")
            } else if !early {
                try NativeTreeReplacementQA.require(blocked && retained != nil && !SafeFileOperations.exists(original),
                    "Local-cloud Cancel missed committed local retention")
            }
            let held = root.appendingPathComponent("HeldOwnedObject")
            let tampered = mode == "foreign-retained" ? retained :
                (mode == "foreign-target" || mode == "foreign-published" ? final : nil)
            if let tampered { try fm.moveItem(at: tampered, to: held); try fm.copyItem(at: held, to: tampered) }
            let writes = target.mutations.count
            target.held = false
            try queue!.control(id, .cancel)
            try await NativeTreeReplacementQA.wait { ![.running, .queued].contains(queue!.snapshot()[0].state) }
            try NativeTreeReplacementQA.require(target.mutations.count == writes, "Local-cloud Cancel reconciliation mutated provider")
            if early {
                if let replacement {
                    let snapshot = queue!.snapshot()[0]
                    let backup = target.root.appendingPathComponent(replacement.recoveryName)
                    if mode == "upload" {
                        guard let uploaded = target.mutations.last(where: { $0.hasPrefix("upload:") }) else {
                            throw CloudConnection.failure("cloud_invalid")
                        }
                        let temporary = target.root.appendingPathComponent(String(uploaded.dropFirst("upload:".count)))
                        try NativeTreeReplacementQA.require(temporary != final && Data(contentsOf: temporary) == bytes,
                            "Early replacement Cancel lost the unacknowledged private upload")
                    }
                    try NativeTreeReplacementQA.require(snapshot.state == .failed && snapshot.cancellationRecoveryRequired == true &&
                        snapshot.holdsReservation && !snapshot.canForget && (try queue!.result(id)) == nil &&
                        Data(contentsOf: original) == bytes && Data(contentsOf: backup) == oldBytes &&
                        !SafeFileOperations.exists(final),
                        "Early replacement Cancel lost its original target or recovery authority")
                    print("PASS local-cloud replacement Cancel at \(mode) retains source, target backup and reservation; own fixture \(root.path)")
                    continue
                }
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .cancelled && (try queue!.result(id)) == nil && Data(contentsOf: original) == bytes,
                    "Early local-cloud Cancel changed local source or fabricated success")
                print("PASS local-cloud file Cancel before publication preserves visible original; replacing=\(replacing); own fixture \(root.path)")
                continue
            }
            if let tampered {
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && queue!.snapshot()[0].cancellationRecoveryRequired == true &&
                    queue!.snapshot()[0].holdsReservation && !queue!.snapshot()[0].canForget && (try queue!.result(id)) == nil,
                    "Uncertain local-cloud cancellation discarded recovery authority")
                queue = nil; let reads = target.listRequests
                queue = try .init(directory: root.appendingPathComponent("Queue"), reconcileCancellation: adapter.reconcileCancellation,
                    validateBindings: adapter.validateBindings, execute: adapter.execute)
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].cancellationRecoveryRequired == true && target.listRequests == reads,
                    "Local-cloud recovery lost marker or auto-contacted provider")
                try fm.removeItem(at: tampered); try fm.moveItem(at: held, to: tampered)
                try queue!.resume(id)
                try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
            }
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed && target.mutations.count == writes,
                "Late local-cloud Cancel discarded completion or replayed upload")
            guard case .cloud(let record) = try queue!.result(id)?.operations.first, let undo = record.undo else { throw CloudConnection.failure("cloud_invalid") }
            let completedAsCopy = published && tampered == nil
            try NativeTreeReplacementQA.require(record.actionKey == (completedAsCopy ? "copy" : "move") &&
                (undo.localSourceRestore == nil) == completedAsCopy,
                "Upload cancellation or explicit Resume recorded the wrong source disposition")
            let historyRoot = root.appendingPathComponent("History")
            do {
                let history = try CommanderHistoryStore(directory: historyRoot)
                try await adapter.commitCompleted(queue!, id: id) { receipt, operations in
                    _ = try history.acceptCloud(id: receipt, operations: operations)
                }
            }
            let history = try CommanderHistoryStore(directory: historyRoot).snapshot().history
            guard history.count == 1, case .cloud(let saved) = history.first,
                  let savedUndo = saved.undo, savedUndo == undo else { throw CloudConnection.failure("cloud_invalid") }
            _ = try await PersistentOnlineUndo.undo(savedUndo, client: target.client())
            try NativeTreeReplacementQA.require(try Data(contentsOf: original) == bytes &&
                (replacing ? Data(contentsOf: final) == oldBytes : !SafeFileOperations.exists(final)), "Local-cloud Cancel lost exact two-sided Undo")
            print("PASS local-cloud file Cancel \(mode): immutable local/provider identity, read-only reconciliation, durable reopen/retry and two-sided Undo; replacing=\(replacing); own fixture \(root.path)")
        }
        }
    }
    static func providerUndoChild(_ root: URL) async throws {
        let prefix = "/private/tmp/OpenCommander-ProviderUndoIdentity-"
        guard root.path.hasPrefix(prefix), UUID(uuidString: String(root.path.dropFirst(prefix.count))) != nil,
              let physical = realpath(root.path, nil) else { throw CloudConnection.failure("cloud_invalid") }
        defer { free(physical) }
        guard String(cString: physical) == root.path else { throw CloudConnection.failure("cloud_invalid") }
        let spec: Spec
        do {
            let store = try CommanderPrivateStore(root.appendingPathComponent("Handoff"))
            guard let data = try store.read("context.json", maximum: 8192) else { throw CloudConnection.failure("cloud_invalid") }
            spec = try JSONDecoder().decode(Spec.self, from: data)
        }
        guard spec.phase == "undo-completed", spec.source.kind == "drive", spec.target.kind == "dropbox",
              spec.source.remote == "test", spec.target.remote == "test", spec.source.root.isEmpty, spec.target.root.isEmpty,
              spec.source.configPath == root.appendingPathComponent("Source/NOT-A-REAL-CONFIG").path,
              spec.target.configPath == root.appendingPathComponent("Target/NOT-A-REAL-CONFIG").path else { throw CloudConnection.failure("cloud_invalid") }
        let source = try Backend(root.appendingPathComponent("Source"), profile: spec.source)
        let target = try Backend(root.appendingPathComponent("Target"), profile: spec.target)
        let history = try CommanderHistoryStore(directory: root.appendingPathComponent("History")).snapshot()
        guard history.history.count == 1, case .cloud(let record) = history.history[0], let undo = record.undo,
              undo.kind == "replacement", undo.endpoint == target.endpoint, undo.current.path == "/Owned.txt",
              undo.sourceRestore == nil, undo.localSourceRestore == nil, undo.localCopyUndo == nil else { throw CloudConnection.failure("cloud_invalid") }
        _ = try await PersistentOnlineUndo.undo(undo, client: target.client(), sourceClient: source.client())
        try CommanderPrivateStore(root.appendingPathComponent("Handoff")).write(Data("undo-completed".utf8), name: "undo-completed.txt", maximum: 64)
        print("EXPECTED_KILL own provider Undo child after verified restoration, before History completion acknowledgment"); fflush(stdout)
        guard kill(getpid(), SIGKILL) == 0 else { throw POSIXError(.EIO) }
        while true { pause() }
    }
}
