import Foundation
import Darwin

func require(_ value: @autoclosure () -> Bool, _ message: String) { if !value() { fatalError(message) } }
func checked(_ value: Bool, _ message: String) { require(value, message) }
func rejected(_ action: () throws -> Void, _ message: String) { do { try action(); fatalError(message) } catch {} }

func verifyLateMoveControls(sourceParent: URL, targetParent: URL) throws {
    let stoppedSource = sourceParent.appendingPathComponent("stopped-source")
    let stoppedTarget = targetParent.appendingPathComponent("stopped-target")
    let originalBytes = Data("source kept after publication".utf8)
    let previousBytes = Data("previous destination".utf8)
    try originalBytes.write(to: stoppedSource)
    try previousBytes.write(to: stoppedTarget)
    let stoppedStage = try DurableTreeTransfer.create(source: stoppedSource, destination: stoppedTarget,
                                                      move: true, replace: true)
    var pauseAfterPublication = false
    let interrupted = try DurableTreeTransfer.resume(stoppedStage, control: { pauseAfterPublication ? .pause : .proceed },
                                                      activity: { if $0.phase == .moving { pauseAfterPublication = true } })
    require(interrupted.state == .paused, "Pause after publication retired the source")
    let publishedWhilePaused = try Data(contentsOf: stoppedTarget)
    let sourceWhilePaused = try Data(contentsOf: stoppedSource)
    require(publishedWhilePaused == originalBytes && sourceWhilePaused == originalBytes, "Pause changed either version")
    let stopped = try DurableTreeTransfer.resume(stoppedStage, control: { .cancel }, discardCancelledPayload: true)
    require(stopped.state == .completed && stopped.quarantine == nil, "Late Cancel did not keep the published copy")
    let copyUndo = try DurableTreeTransfer.verifiedUndo(stoppedStage)
    try copyUndo.undo(move: false)
    let sourceAfterCopyUndo = try Data(contentsOf: stoppedSource)
    let targetAfterCopyUndo = try Data(contentsOf: stoppedTarget)
    require(sourceAfterCopyUndo == originalBytes && targetAfterCopyUndo == previousBytes,
            "Copy Undo changed its source or lost the previous destination")
    print("PASS pause after publication keeps both versions; late Cancel retains a verified copy with replacement Undo")
}

func cleanupFixture(_ mount: URL) -> URL {
    let fixture = mount.deletingLastPathComponent()
    require(mount.lastPathComponent == "mount" && fixture.path.hasPrefix("/private/tmp/OpenCommander-TreeCleanup-"),
            "Own cleanup image required")
    return fixture
}
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--crash-during-cleanup" {
    let stage = URL(fileURLWithPath: CommandLine.arguments[2])
    let mount = stage.deletingLastPathComponent(), fixture = cleanupFixture(mount)
    let saved = try DurableTreeTransfer.inspect(stage)
    require(saved.source.hasPrefix(fixture.path + "/source-") &&
            saved.destination.hasPrefix(mount.path + "/destination-"), "Journal points outside the cleanup fixture")
    _ = try DurableTreeTransfer.resume(stage, activity: {
        if $0.phase == .moving { _ = kill(getpid(), SIGKILL) }
    })
    fatalError("Expected process kill at cleanup")
}
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--external-cleanup" {
    let fm = FileManager.default
    let mount = URL(fileURLWithPath: CommandLine.arguments[2]), fixture = cleanupFixture(mount)
    let sourceDevice = try fm.attributesOfItem(atPath: fixture.path)[.systemNumber] as? NSNumber
    let targetDevice = try fm.attributesOfItem(atPath: mount.path)[.systemNumber] as? NSNumber
    require(sourceDevice != nil && targetDevice != nil && sourceDevice != targetDevice, "Cleanup test needs two actual file systems")
    let original = Data((0..<1_048_576).map { UInt8($0 % 251) })
    let changed = Data("Independent source edit after interruption".utf8)
    let previous = Data("Previous destination version".utf8)
    for replace in [false, true] {
        let source = fixture.appendingPathComponent("source-\(replace)")
        let destination = mount.appendingPathComponent("destination-\(replace)")
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        let leaf = source.appendingPathComponent("Probe.bin")
        let published = destination.appendingPathComponent("Probe.bin")
        try original.write(to: leaf, options: .withoutOverwriting)
        if replace { try previous.write(to: destination, options: .withoutOverwriting) }
        let stage = try DurableTreeTransfer.create(source: source, destination: destination, move: true, replace: replace)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--crash-during-cleanup", stage.path]
        try child.run()
        child.waitUntilExit()
        require(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "Wrong cleanup interruption")
        let durable = try DurableTreeTransfer.inspect(stage)
        let before = try Data(contentsOf: published)
        require(durable.phase == .moving && before == original && fm.fileExists(atPath: leaf.path),
                "Process interrupted before target publication or after source cleanup")
        if replace {
            try changed.write(to: leaf, options: .atomic)
            do {
                _ = try DurableTreeTransfer.resume(stage)
                fatalError("Changed original was retired")
            } catch DurableFileCopy.Failure.changedSource {}
            let after = try DurableTreeTransfer.inspect(stage)
            let publishedBytes = try Data(contentsOf: published), sourceBytes = try Data(contentsOf: leaf)
            let backup = try Data(contentsOf: stage.appendingPathComponent("previous"))
            require(after.phase == .moving && sourceBytes == changed && publishedBytes == original && backup == previous,
                    "Changed source, verified destination, or previous version was lost")
            print("PASS cross-volume SIGKILL and changed-source recovery preserve the published tree, source edit and replacement backup")
        } else {
            let result = try DurableTreeTransfer.resume(stage)
            require(result.state == .completed && !fm.fileExists(atPath: source.path), "Cold cleanup failed")
            let retained = try Data(contentsOf: result.quarantine!.appendingPathComponent("Probe.bin"))
            require(retained == original, "Original source changed during cleanup")
            try DurableTreeTransfer.verifiedUndo(stage).undo(move: true)
            let restored = try Data(contentsOf: leaf)
            require(restored == original && !fm.fileExists(atPath: destination.path), "Cold cleanup Undo failed")
            print("PASS cross-volume SIGKILL before source retirement, exact cold completion and verified Undo")
        }
    }
    try verifyLateMoveControls(sourceParent: fixture, targetParent: mount)
    exit(0)
}

// Separate executable process, stopped only after its first durable entry.
if CommandLine.arguments.count == 3, ["--crash-after-entry", "--reject-checkpoint-pipe"].contains(CommandLine.arguments[1]) {
    let stage = URL(fileURLWithPath: CommandLine.arguments[2])
    guard stage.deletingLastPathComponent().path.hasPrefix("/private/tmp/OpenCommander-TreeTests-"),
          UUID(uuidString: String(stage.deletingLastPathComponent().lastPathComponent.dropFirst("OpenCommander-TreeTests-".count))) != nil else { fatalError("Owned fixture required") }
    if CommandLine.arguments[1] == "--reject-checkpoint-pipe" {
        do {
            _ = try DurableTreeTransfer.inspect(stage)
            exit(1)
        } catch DurableFileCopy.Failure.invalidJournal {
            exit(0)
        }
    }
    let proof = try DurableTreeTransfer.inspect(stage)
    let parent = stage.deletingLastPathComponent().path + "/"
    guard proof.source.hasPrefix(parent), proof.destination.hasPrefix(parent) else { fatalError("Outside fixture") }
    _ = try DurableTreeTransfer.resume(stage, fileProgress: { completed, _ in
        if completed == 1 { _ = kill(getpid(), SIGKILL) }
    })
    fatalError("Expected interruption did not happen")
}
let fm = FileManager.default
let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-TreeTests-\(UUID().uuidString)", isDirectory: true)
try fm.createDirectory(at: root, withIntermediateDirectories: false)
defer { try? fm.removeItem(at: root) }
let source = root.appendingPathComponent("Quelle")
try fm.createDirectory(at: source.appendingPathComponent("Unterordner"), withIntermediateDirectories: true)
let bytes = Data(repeating: 23, count: 3 * 1024 * 1024)
try bytes.write(to: source.appendingPathComponent("Unterordner/Grüsse.bin"))
try Data("versteckt".utf8).write(to: source.appendingPathComponent(".hidden"))
try fm.createSymbolicLink(atPath: source.appendingPathComponent("link").path, withDestinationPath: "/does/not/exist")
let destination = root.appendingPathComponent("Ziel")
let wrongTarget = root.appendingPathComponent("WrongVolume")
let wrongStage = try DurableTreeTransfer.create(source: source, destination: wrongTarget, move: false, replace: false)
var wrongJournal = try DurableTreeTransfer.inspect(wrongStage)
wrongJournal.targetVolume = "different-volume"
let wrongJournalURL = wrongStage.appendingPathComponent("root.json")
let wrongBytes = try JSONEncoder().encode(wrongJournal)
try wrongBytes.write(to: wrongJournalURL)
let wrongEntries = try Set(fm.contentsOfDirectory(atPath: wrongStage.path))
rejected({ _ = try DurableTreeTransfer.resume(wrongStage) }, "Wrong tree target volume accepted")
let afterWrongEntries = try Set(fm.contentsOfDirectory(atPath: wrongStage.path))
let afterWrongJournal = try Data(contentsOf: wrongJournalURL)
require(afterWrongEntries == wrongEntries && !afterWrongEntries.contains("root.lock") &&
        afterWrongJournal == wrongBytes && !SafeFileOperations.exists(wrongTarget),
        "Wrong target received a tree lock, journal write or output")
print("PASS tree refuses wrong target volume before any stage writes")
do {
    let target = root.appendingPathComponent("WrongSourceVolume")
    let stage = try DurableTreeTransfer.create(source: source, destination: target, move: false, replace: false)
    var journal = try DurableTreeTransfer.inspect(stage)
    journal.sourceVolume = "different-source-volume"
    let journalURL = stage.appendingPathComponent("root.json")
    let before = try JSONEncoder().encode(journal)
    try before.write(to: journalURL)
    do {
        _ = try DurableTreeTransfer.resume(stage)
        fatalError("Wrong tree source volume accepted")
    } catch DurableFileCopy.Failure.sourceVolumeChanged {}
    let after = try Data(contentsOf: journalURL)
    require(after == before && !SafeFileOperations.exists(target),
            "Wrong source volume rewrote the tree journal or published an output")
    print("PASS wrong tree source volume reports its specific reason before publication")
}
do {
    let target = root.appendingPathComponent("CheckpointPipeTarget")
    let stage = try DurableTreeTransfer.create(source: source, destination: target, move: false, replace: false)
    var copiedEntries = 0
    let paused = try DurableTreeTransfer.resume(stage, control: { copiedEntries > 0 ? .pause : .proceed },
                                                fileProgress: { done, _ in copiedEntries = done })
    require(paused.state == .paused && copiedEntries >= 1, "Expected a partial tree with durable entries")
    let entries = stage.appendingPathComponent("entries")
    let leafName = try fm.contentsOfDirectory(atPath: entries.path).first(where: { $0.hasSuffix(".json") })!
    for file in [stage.appendingPathComponent("root.json"), entries.appendingPathComponent(leafName)] {
        let saved = root.appendingPathComponent("HeldCheckpoint")
        try fm.moveItem(at: file, to: saved)
        require(mkfifo(file.path, 0o600) == 0, "Could not create owned checkpoint pipe")
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--reject-checkpoint-pipe", stage.path]
        try child.run()
        let deadline = Date().addingTimeInterval(3)
        while child.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        if child.isRunning {
            child.terminate()
            child.waitUntilExit()
            fatalError("Reading \(file.lastPathComponent) blocked on an owned checkpoint pipe")
        }
        child.waitUntilExit()
        require(child.terminationReason == .exit && child.terminationStatus == 0, "Checkpoint pipe was not rejected")
        var info = stat()
        require(lstat(file.path, &info) == 0 && info.st_mode & S_IFMT == S_IFIFO, "Pipe rejection changed the checkpoint")
        try fm.removeItem(at: file)
        try fm.moveItem(at: saved, to: file)
    }
    let resumed = try DurableTreeTransfer.resume(stage)
    require(resumed.state == .completed, "Restored tree checkpoint did not resume")
    let copied = try Data(contentsOf: target.appendingPathComponent("Unterordner/Grüsse.bin"))
    require(copied == bytes, "Restored tree checkpoint changed output bytes")
    print("PASS tree refuses root and leaf checkpoint pipes without blocking; exact restored journals resume")
}
do {
    let own = root.appendingPathComponent("CancelTree")
    let target = root.appendingPathComponent("CancelOutput")
    try fm.createDirectory(at: own, withIntermediateDirectories: false)
    let first = Data("completed owned leaf".utf8)
    try first.write(to: own.appendingPathComponent("A.txt"))
    try bytes.write(to: own.appendingPathComponent("Z.bin"))
    let stage = try DurableTreeTransfer.create(source: own, destination: target, move: false, replace: false)
    var transferred: Int64 = 0
    let paused = try DurableTreeTransfer.resume(stage, control: { transferred >= 1024 * 1024 ? .pause : .proceed },
                                                progress: { count, _ in transferred = count })
    let saved = try DurableTreeTransfer.inspect(stage)
    let child = URL(fileURLWithPath: saved.entries.first(where: { $0.path == "Z.bin" })!.stage!)
    let childPayload = child.appendingPathComponent("payload")
    let completeLeaf = stage.appendingPathComponent("payload/A.txt")
    let foreign = stage.appendingPathComponent("payload/Foreign.txt")
    let foreignBytes = Data("unrelated sibling".utf8)
    let moved = root.appendingPathComponent("MovedOriginalLeaf")
    require(paused.state == .paused && fm.fileExists(atPath: childPayload.path) &&
            fm.fileExists(atPath: completeLeaf.path), "Expected completed and partial leaves")
    try foreignBytes.write(to: foreign)
    try fm.moveItem(at: completeLeaf, to: moved)
    try first.write(to: completeLeaf) // same bytes, different inode
    do {
        _ = try DurableTreeTransfer.resume(stage, control: { .cancel }, discardCancelledPayload: true)
        fatalError("Cancellation removed a substituted leaf")
    } catch DurableFileCopy.Failure.changedPartial {}
    require(fm.fileExists(atPath: completeLeaf.path) && !fm.fileExists(atPath: childPayload.path),
            "Wrong tree leaf was removed or owned child partial was retained")
    try fm.removeItem(at: completeLeaf)
    try fm.moveItem(at: moved, to: completeLeaf)
    let stopped = try DurableTreeTransfer.resume(stage, control: { .cancel }, discardCancelledPayload: true)
    let sibling = try Data(contentsOf: foreign)
    let sourceLeaf = try Data(contentsOf: own.appendingPathComponent("A.txt"))
    require(stopped.state == .cancelled && !fm.fileExists(atPath: completeLeaf.path) &&
            !fm.fileExists(atPath: target.path) && sibling == foreignBytes && sourceLeaf == first,
            "Tree cleanup lost source, published output or removed an unrelated entry")
    let repeated = try DurableTreeTransfer.resume(stage, control: { .cancel }, discardCancelledPayload: true)
    require(repeated.state == .cancelled, "Cancelled tree cleanup is not retryable")
    print("PASS tree cancellation discards owned completed and partial leaves, refuses same-byte substituted inode, and preserves unrelated entries")
}
var plannedFiles: [Int] = []
let stage = try DurableTreeTransfer.create(source: source, destination: destination, move: false, replace: false,
    planningProgress: { count in
        require(!SafeFileOperations.exists(destination), "planning published the target")
        plannedFiles.append(count)
    })
require(plannedFiles == [1, 2, 3], "planning must report each file and symbolic link once, excluding directories")
print("PASS tree planning reports checked leaves before target creation")
var transferred: Int64 = 0
let paused = try DurableTreeTransfer.resume(stage, control: { transferred >= 1024 * 1024 ? .pause : .proceed }, progress: { copied, _ in transferred = copied })
require(paused.state == .paused, "tree did not pause")
require(!SafeFileOperations.exists(destination), "partial tree published")
var activities: [DurableFileCopy.Activity] = []
var fileCounts: [(Int, Int)] = []
let completed = try DurableTreeTransfer.resume(stage, fileProgress: { fileCounts.append(($0, $1)) }, activity: { activities.append($0) })
require(completed.state == .completed, "tree resume failed")
require(fileCounts.last?.0 == 3 && fileCounts.allSatisfy { $0.1 == 3 && $0.0 >= 0 && $0.0 <= 3 }, "tree file counts exclude directories and include symlinks")
require(zip(fileCounts, fileCounts.dropFirst()).allSatisfy { $0.0.0 <= $0.1.0 }, "resumed tree counts regressed or double counted saved files")
let content = try Data(contentsOf: destination.appendingPathComponent("Unterordner/Grüsse.bin"))
require(content == bytes, "tree contents wrong")
let link = try fm.destinationOfSymbolicLink(atPath: destination.appendingPathComponent("link").path)
require(link == "/does/not/exist", "link followed or changed")
let visible = try fm.contentsOfDirectory(atPath: destination.path)
require(!visible.contains(where: { $0.hasPrefix(".OpenCommanderTransfer-") }), "private journals published")
let nested = try fm.contentsOfDirectory(atPath: destination.appendingPathComponent("Unterordner").path)
require(nested.count == 1, "child journal leaked")
require(activities.contains { $0.phase == .verifying && $0.done == $0.total && $0.total > 0 }, "whole tree hashing reports verified bytes")
require(activities.contains { $0.phase == .checkingPartial && $0.total > 0 }, "tree forwards unfinished-file verification progress")
require(activities.contains { $0.phase == .publishing }, "tree publication phase missing")
print("PASS directory/source verification byte counts and resumed child-file checking are separate from copying")
print("PASS Unicode/hidden/link directory copy, mid-file pause/resume and no published child journals")

do {
    let origin = root.appendingPathComponent("exact-name-source")
    let target = root.appendingPathComponent("exact-name-target")
    let directoryName = "Gr\u{00fc}\u{00df}e #1"
    let leafName = "Pr\u{00fc}fung %25.bin"
    let linkName = "Li\u{00e9}n"
    let sourceDirectory = origin.path + "/" + directoryName
    try fm.createDirectory(at: origin, withIntermediateDirectories: false)
    require(mkdir(sourceDirectory, 0o700) == 0, "could not create exact source directory name")
    let leafBytes = Data(repeating: 0x71, count: 2 * 1024 * 1024)
    let seed = origin.appendingPathComponent("seed")
    try leafBytes.write(to: seed)
    require(rename(seed.path, sourceDirectory + "/" + leafName) == 0, "could not create exact source file name")
    require(symlink(leafName, sourceDirectory + "/" + linkName) == 0, "could not create exact source link name")
    let stage = try DurableTreeTransfer.create(source: origin, destination: target, move: false, replace: false)
    var copied: Int64 = 0
    let paused = try DurableTreeTransfer.resume(stage, control: { copied > 0 ? .pause : .proceed },
                                                progress: { bytes, _ in copied = bytes })
    require(paused.state == .paused && !SafeFileOperations.exists(target), "partially copied Unicode tree was published")
    let result = try DurableTreeTransfer.resume(stage)
    require(result.state == .completed, "Unicode tree did not resume")
    let names = try fm.contentsOfDirectory(atPath: target.path)
    require(names.count == 1 && names[0].utf8.elementsEqual(directoryName.utf8), "directory UTF-8 changed")
    let targetDirectory = target.path + "/" + directoryName
    let leaves = try fm.contentsOfDirectory(atPath: targetDirectory)
    require(Set(leaves.map { Data($0.utf8) }) == Set([Data(leafName.utf8), Data(linkName.utf8)]), "leaf UTF-8 changed")
    let file = URL.nativeFileURL(targetDirectory + "/" + leafName)
    let contents = try Data(contentsOf: file)
    let linkTarget = try fm.destinationOfSymbolicLink(atPath: targetDirectory + "/" + linkName)
    require(contents == leafBytes && linkTarget.utf8.elementsEqual(leafName.utf8), "file bytes or link text changed")
    try DurableTreeTransfer.verifiedUndo(stage).undo(move: false)
    require(!SafeFileOperations.exists(target) && SafeFileOperations.exists(origin), "Undo touched the source or retained the target")
    print("PASS exact nested directory, file and symlink UTF-8 names survive pause, resume and Undo")
}

do {
    let source = root.appendingPathComponent("publication-retry-source")
    let target = root.appendingPathComponent("publication-retry-target")
    try fm.createDirectory(at: source, withIntermediateDirectories: false)
    let data = Data(repeating: 0x61, count: 3 * 1024 * 1024)
    try data.write(to: source.appendingPathComponent("large.zip"))
    let stage = try DurableTreeTransfer.create(source: source, destination: target, move: false, replace: false)
    do {
        _ = try DurableTreeTransfer.resume(stage, publish: { _, _ in throw POSIXError(.EINVAL) })
        fatalError("The first publication should fail with EINVAL")
    } catch let error as POSIXError {
        require(error.code == .EINVAL, "Publication failure was replaced with a different error")
    }
    let staged = stage.appendingPathComponent("payload/large.zip")
    var original = stat()
    require(lstat(staged.path, &original) == 0, "No staged file after failed publication")
    checked(try DurableTreeTransfer.inspect(stage).phase == .publishing &&
            !SafeFileOperations.exists(target), "Failed publication did not retain a private staging checkpoint")
    var byteUpdates = 0
    var activities: [DurableFileCopy.Activity] = []
    let completed = try DurableTreeTransfer.resume(stage,
        progress: { _, _ in byteUpdates += 1 }, activity: { activities.append($0) })
    let final = target.appendingPathComponent("large.zip")
    var published = stat()
    require(lstat(final.path, &published) == 0 && published.st_ino == original.st_ino,
            "Publication replay replaced the file rather than reusing its staged inode")
    require(completed.state == .completed && completed.bytes == Int64(data.count) && byteUpdates == 0,
            "Publication replay recopied data or produced a wrong completion")
    require(activities.contains { $0.phase == .publishing }, "Publication replay phase missing")
    checked(try Data(contentsOf: final) == data &&
            Data(contentsOf: source.appendingPathComponent("large.zip")) == data,
            "Publication replay changed source or output contents")
    print("PASS rejected publication reopens complete staging, reuses the inode without copying and preserves exact bytes")
}

do {
    let source = root.appendingPathComponent("published-pause-source")
    let target = root.appendingPathComponent("published-pause-target")
    try fm.createDirectory(at: source, withIntermediateDirectories: false)
    let data = Data(repeating: 0x72, count: 3 * 1024 * 1024)
    try data.write(to: source.appendingPathComponent("test.bin"))
    let stage = try DurableTreeTransfer.create(source: source, destination: target, move: false, replace: false)
    var published = false
    var wantPause = false
    let stopped = try DurableTreeTransfer.resume(stage, control: { wantPause ? .pause : .proceed },
        activity: {
            if published && $0.phase == .verifying && $0.done > 0 { wantPause = true }
        }, publish: { from, to in
            guard renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 else { throw POSIXError(.EIO) }
            published = true
        })
    checked(try DurableTreeTransfer.inspect(stage).phase == .published && wantPause && stopped.state == .paused,
            "Pausing during published byte verification lost the durable publication state")
    let output = target.appendingPathComponent("test.bin")
    var before = stat()
    require(lstat(output.path, &before) == 0, "Published test file missing")
    let resumed = try DurableTreeTransfer.resume(stage, publish: { _, _ in fatalError("Resume published twice") })
    var after = stat()
    require(lstat(output.path, &after) == 0 && after.st_ino == before.st_ino &&
            resumed.state == .completed && resumed.bytes == Int64(data.count), "Resume replaced the published file or lost completion")
    checked(try Data(contentsOf: output) == data && Data(contentsOf: source.appendingPathComponent("test.bin")) == data,
            "Resume changed the source or destination bytes")
    print("PASS Pause interrupts published-tree byte verification and Resume reuses the exact published tree")
}

do {
    let source = root.appendingPathComponent("move-source-digest")
    let target = root.appendingPathComponent("move-target-digest")
    let content = Data(repeating: 0x39, count: 1024 * 1024)
    try content.write(to: source)
    let stage = try DurableTreeTransfer.create(source: source, destination: target, move: true, replace: false)
    var checkingSource = false
    var retirementChecks = 0
    let paused = try DurableTreeTransfer.resume(stage, control: {
        guard checkingSource else { return .proceed }
        retirementChecks += 1
        return retirementChecks >= 5 ? .pause : .proceed
    }, activity: { if $0.phase == .moving { checkingSource = true } })
    checked(try DurableTreeTransfer.inspect(stage).phase == .moving && paused.state == .paused &&
            Data(contentsOf: source) == content && Data(contentsOf: target) == content,
            "Pause during the source digest lost the verified target or retired the source")
    let completed = try DurableTreeTransfer.resume(stage, publish: { _, _ in fatalError("Resume republished the target") })
    require(completed.state == .completed && !SafeFileOperations.exists(source), "Resume did not finish the original move")
    try DurableTreeTransfer.verifiedUndo(stage).undo(move: true)
    checked(try Data(contentsOf: source) == content && !SafeFileOperations.exists(target), "Undo did not restore the exact source")
    print("PASS Pause interrupts the pre-retirement source hash; Resume and Undo keep exact bytes")
}

let priorityTarget = root.appendingPathComponent("priority")
let priorityStage = try DurableTreeTransfer.create(source: source, destination: priorityTarget, move: false, replace: false)
var checkpoint: Int64 = 0
let priorityPause = try DurableTreeTransfer.resume(priorityStage, control: { checkpoint >= 1024 * 1024 ? .pause : .proceed }, progress: { value, _ in checkpoint = value })
require(priorityPause.state == .paused, "priority fixture did not pause")
let hiddenOutput = priorityStage.appendingPathComponent("payload/.hidden")
try Data("corrupt!".utf8).write(to: hiddenOutput)
var resumedProgress: [Int64] = []
rejected({ _ = try DurableTreeTransfer.resume(priorityStage, progress: { bytes, _ in resumedProgress.append(bytes) }) }, "changed completed output accepted")
let priorityJournal = try DurableTreeTransfer.inspect(priorityStage)
require(priorityJournal.entries.first { $0.path.hasSuffix("Grüsse.bin") }?.output != nil, "unfinished file was not continued before checking completed output")
require(resumedProgress.allSatisfy { $0 >= checkpoint }, "resume lost displayed checkpoint bytes")
require(!SafeFileOperations.exists(priorityTarget), "corrupt tree published")
print("PASS unfinished-file-first resume preserves progress and still refuses changed completed data before publication")

let oldTarget = root.appendingPathComponent("replace")
let old = Data("alte Datei".utf8); try old.write(to: oldTarget)
let replacement = try DurableTreeTransfer.create(source: source, destination: oldTarget, move: false, replace: true)
rejected({ _ = try DurableTreeTransfer.resume(replacement, publish: { _, _ in throw CocoaError(.fileWriteUnknown) }) }, "injected publication failure ignored")
let retained = try Data(contentsOf: oldTarget)
require(retained == old, "failed replacement did not restore old destination")
let replaced = try DurableTreeTransfer.resume(replacement)
require(replaced.state == .completed && replaced.backup != nil, "replacement retry failed")
let undoCopy = FileUndoRecord(source: source, destination: oldTarget, replacedBackup: replaced.backup)
try undoCopy.undo(move: false)
let restored = try Data(contentsOf: oldTarget)
require(restored == old, "replacement undo failed")
print("PASS failed replacement restores old data; retry and Undo restore previous destination")

// Re-create the saved boundary after displacement but before publication.
// Cancel must restore the previous public object without publishing the copy.
do {
    let target = root.appendingPathComponent("CancelReplacingTree")
    try fm.createDirectory(at: target, withIntermediateDirectories: false)
    let previous = target.appendingPathComponent("Previous.txt")
    let original = Data("exact previous tree".utf8)
    try original.write(to: previous)
    let stage = try DurableTreeTransfer.create(source: source, destination: target, move: false, replace: true)
    rejected({ _ = try DurableTreeTransfer.resume(stage, publish: { _, _ in throw POSIXError(.EIO) }) },
             "Fixture publication should fail")
    let rootFile = stage.appendingPathComponent("root.json")
    var encoded = try JSONSerialization.jsonObject(with: Data(contentsOf: rootFile)) as! [String: Any]
    encoded["phase"] = "publishing"
    try JSONSerialization.data(withJSONObject: encoded).write(to: rootFile)
    try fm.moveItem(at: target, to: stage.appendingPathComponent("previous"))
    let stopped = try DurableTreeTransfer.resume(stage, control: { .cancel }, discardCancelledPayload: true)
    let retained = try Data(contentsOf: previous)
    require(stopped.state == .cancelled && stopped.payloadDiscarded && retained == original &&
            !SafeFileOperations.exists(stage.appendingPathComponent("payload")),
            "Cancellation failed to restore the displaced previous tree")
    print("PASS cancel before publication restores displaced previous tree and removes only its private copy")
}

let moveTarget = root.appendingPathComponent("move")
let moveStage = try DurableTreeTransfer.create(source: source, destination: moveTarget, move: true, replace: false)
let moved = try DurableTreeTransfer.resume(moveStage)
require(moved.state == .completed && !SafeFileOperations.exists(source), "source not moved")
require(moved.quarantine != nil && SafeFileOperations.exists(moved.quarantine!), "original source not retained")
let undoMove = FileUndoRecord(source: source, destination: moveTarget, replacedBackup: nil, quarantinedSource: moved.quarantine)
try undoMove.undo(move: true)
require(SafeFileOperations.exists(source) && !SafeFileOperations.exists(moveTarget), "move undo failed")
let returned = try Data(contentsOf: source.appendingPathComponent("Unterordner/Grüsse.bin"))
require(returned == bytes, "original source bytes not restored")
print("PASS phased directory move retains original until publication; Undo restores original source")

try verifyLateMoveControls(sourceParent: root, targetParent: root)

let racingSource = root.appendingPathComponent("racing-source")
let racingTarget = root.appendingPathComponent("racing-target")
try Data("source at start".utf8).write(to: racingSource)
try Data("old destination".utf8).write(to: racingTarget)
let racingStage = try DurableTreeTransfer.create(source: racingSource, destination: racingTarget, move: true, replace: true)
rejected({ _ = try DurableTreeTransfer.resume(racingStage, publish: { from, to in
    try fm.moveItem(at: from, to: to)
    try Data("externally changed source".utf8).write(to: racingSource)
}) }, "post-publication source change accepted as move success")
let racingPublished = try Data(contentsOf: racingTarget), racingOriginal = try Data(contentsOf: racingSource)
require(racingPublished == Data("source at start".utf8) && racingOriginal == Data("externally changed source".utf8),
        "failed cleanup lost published target or changed source")
let racingPrevious = try Data(contentsOf: racingStage.appendingPathComponent("previous"))
require(racingPrevious == Data("old destination".utf8), "failed cleanup lost the previous destination")
rejected({ _ = try DurableTreeTransfer.resume(racingStage) }, "changed source resumed after interrupted cleanup")
let racingRetry = try Data(contentsOf: racingTarget)
let racingJournal = try DurableTreeTransfer.inspect(racingStage)
require(racingRetry == racingPublished && racingJournal.phase == .moving, "retry changed the verified target or lost the cleanup phase")
print("PASS post-publication source mutation keeps the verified destination, changed source and previous version")

let changedTarget = root.appendingPathComponent("changed")
let changedStage = try DurableTreeTransfer.create(source: source, destination: changedTarget, move: false, replace: false)
try Data("changed".utf8).write(to: source.appendingPathComponent(".hidden"))
rejected({ _ = try DurableTreeTransfer.resume(changedStage) }, "changed tree source accepted")
require(!SafeFileOperations.exists(changedTarget), "changed source published")
rejected({ _ = try DurableTreeTransfer.create(source: source, destination: source.appendingPathComponent("nested"), move: true, replace: false) }, "move inside source accepted")
print("PASS changed source and destination-inside-source refused without publication")

// Legacy journals remain supported without rewriting their format during resume.
let legacyTarget = root.appendingPathComponent("legacy-target")
let legacyStage = try DurableTreeTransfer.create(source: source, destination: legacyTarget, move: false, replace: false)
var legacy = try DurableTreeTransfer.inspect(legacyStage)
legacy.version = 1
legacy.preservesEntryPathBytes = nil
try JSONEncoder().encode(legacy).write(to: legacyStage.appendingPathComponent("root.json"))
try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: legacyStage.appendingPathComponent("root.json").path)
try fm.removeItem(at: legacyStage.appendingPathComponent("entries"))
checked(try DurableTreeTransfer.resume(legacyStage).state == .completed, "legacy journal failed")
checked(try DurableTreeTransfer.inspect(legacyStage).version == 1, "legacy journal was silently migrated")
print("PASS legacy version-1 directory journals resume without migration")

let isolatedSource = root.appendingPathComponent("isolated-source")
try fm.createDirectory(at: isolatedSource, withIntermediateDirectories: false)
try Data("first exact bytes".utf8).write(to: isolatedSource.appendingPathComponent("a.txt"))
try Data("second exact bytes".utf8).write(to: isolatedSource.appendingPathComponent("b.txt"))
let interruptedTarget = root.appendingPathComponent("interrupted-target")
let interruptedStage = try DurableTreeTransfer.create(source: isolatedSource, destination: interruptedTarget, move: false, replace: false)
let child = Process()
child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
child.arguments = ["--crash-after-entry", interruptedStage.path]
try child.run(); child.waitUntilExit()
require(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "child did not reach durable checkpoint")
require(!SafeFileOperations.exists(interruptedTarget), "interrupted tree was published")
let interrupted = try DurableTreeTransfer.inspect(interruptedStage)
require(interrupted.version == 2 && interrupted.phase == .copying, "unexpected interrupted phase")
require(interrupted.entries.filter { $0.output != nil }.count == 1, "entry checkpoint lost across process death")
// A complete tree snapshot is not rewritten for entry-only changes.
let unchangedRoot = try JSONDecoder().decode(DurableTreeTransfer.Journal.self, from: Data(contentsOf: interruptedStage.appendingPathComponent("root.json")))
require(unchangedRoot.entries.allSatisfy { $0.output == nil && $0.stage == nil && $0.directoryInode == nil }, "entry changes rewrote full manifest")
let entryFile = interruptedStage.appendingPathComponent("entries/1.json")
let entryBytes = try Data(contentsOf: entryFile)
func writeEntry(_ data: Data) throws {
    try data.write(to: entryFile)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: entryFile.path)
}
try writeEntry(Data("truncated".utf8))
rejected({ _ = try DurableTreeTransfer.resume(interruptedStage) }, "corrupt entry accepted")
try writeEntry(entryBytes)
var foreign = try JSONSerialization.jsonObject(with: entryBytes) as! [String: Any]
foreign["id"] = UUID().uuidString
try writeEntry(JSONSerialization.data(withJSONObject: foreign))
rejected({ _ = try DurableTreeTransfer.inspect(interruptedStage) }, "foreign entry accepted")
try writeEntry(entryBytes)
var changed = try JSONSerialization.jsonObject(with: entryBytes) as! [String: Any]
var changedEntry = changed["entry"] as! [String: Any]
changedEntry["path"] = "../../outside"; changed["entry"] = changedEntry
try writeEntry(JSONSerialization.data(withJSONObject: changed))
rejected({ _ = try DurableTreeTransfer.inspect(interruptedStage) }, "entry changed immutable path")
try writeEntry(entryBytes)
try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: entryFile.path)
rejected({ _ = try DurableTreeTransfer.inspect(interruptedStage) }, "public entry accepted")
try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: entryFile.path)
let savedEntry = root.appendingPathComponent("saved-entry.json")
try fm.moveItem(at: entryFile, to: savedEntry)
try fm.createSymbolicLink(atPath: entryFile.path, withDestinationPath: savedEntry.path)
rejected({ _ = try DurableTreeTransfer.inspect(interruptedStage) }, "symlink entry accepted")
try fm.removeItem(at: entryFile)
try fm.linkItem(at: savedEntry, to: entryFile)
rejected({ _ = try DurableTreeTransfer.inspect(interruptedStage) }, "hardlinked entry accepted")
try fm.removeItem(at: entryFile)
try fm.moveItem(at: savedEntry, to: entryFile)
// Orphaned atomic-write temporaries are never treated as committed checkpoints.
try Data("incomplete".utf8).write(to: interruptedStage.appendingPathComponent("entries/.checkpoint-next-" + UUID().uuidString))
checked(try DurableTreeTransfer.inspect(interruptedStage).entries.filter { $0.output != nil }.count == 1, "uncommitted temporary superseded checkpoint")
let restarted = try DurableTreeTransfer.resume(interruptedStage)
require(restarted.state == .completed, "process-death resume failed")
checked(try SafeFileOperations.snapshot(isolatedSource, rootName: "restart", contentOnly: true) == SafeFileOperations.snapshot(interruptedTarget, rootName: "restart", contentOnly: true), "restart content changed")
let persistedUndo = try DurableTreeTransfer.verifiedCopyUndo(interruptedStage, displaySource: isolatedSource.path)
try persistedUndo.undo(move: false)
require(!SafeFileOperations.exists(interruptedTarget) && SafeFileOperations.exists(isolatedSource), "restarted copy Undo failed")
print("PASS process SIGKILL preserves per-entry checkpoints, exact-byte resume and verified Undo without rewriting full manifest")
print("PASS corrupt/foreign/path-substituted/public/symlink/hardlink entry checkpoints rejected; incomplete atomic writes ignored")

do {
    let input = root.appendingPathComponent("fresh-input")
    let output = root.appendingPathComponent("fresh-output")
    try fm.createDirectory(at: input, withIntermediateDirectories: false)
    let child = input.appendingPathComponent("child")
    try bytes.write(to: child)
    var proof: Data?
    let fresh = try DurableTreeTransfer.create(source: input, destination: output, move: false, replace: false,
                                                freshCopyProof: { proof = $0 })
    require(proof != nil, "expected a fresh local proof")
    var phases: [DurableFileCopy.WorkPhase] = []
    let result = try DurableTreeTransfer.resume(fresh, freshCopyProof: proof, activity: { phases.append($0.phase) })
    require(result.state == .completed, "fresh tree failed")
    checked(try Data(contentsOf: output.appendingPathComponent("child")) == bytes, "fresh output differs")
    require(phases.firstIndex(of: .copying)! < phases.firstIndex(of: .verifying)!, "redundant pre-copy source scan")
    let changed = root.appendingPathComponent("fresh-changed")
    let next = try DurableTreeTransfer.create(source: input, destination: changed, move: false, replace: false,
                                               freshCopyProof: { proof = $0 })
    try Data(repeating: 67, count: bytes.count).write(to: child)
    rejected({ _ = try DurableTreeTransfer.resume(next, freshCopyProof: proof) }, "changed source published")
    require(!fm.fileExists(atPath: changed.path), "changed source visible")
    print("PASS fresh local tree copies before second verification and rejects changed source before publication")
}

do {
    let input = root.appendingPathComponent("early-input")
    let output = root.appendingPathComponent("early-output")
    let nested = input.appendingPathComponent("nested")
    try fm.createDirectory(at: nested, withIntermediateDirectories: true)
    try bytes.write(to: nested.appendingPathComponent("a"))
    try bytes.write(to: input.appendingPathComponent("b"))
    try fm.createSymbolicLink(atPath: input.appendingPathComponent("link").path, withDestinationPath: "nested/a")
    var proof: Data?, started = false, planned = false
    let stage = try DurableTreeTransfer.create(source: input, destination: output, move: false, replace: false,
        freshCopyProof: { proof = $0 }, earlyProgress: { size in
            started = size > 0 && !planned && !fm.fileExists(atPath: output.path)
        }, planningProgress: { _ in planned = true })
    require(started, "APFS did not copy before inventory")
    let result = try DurableTreeTransfer.resume(stage, freshCopyProof: proof)
    require(result.state == .completed, "early transfer failed")
    checked(try Data(contentsOf: output.appendingPathComponent("link")) == bytes, "early nested data differs")
    print("PASS early APFS clone before inventory with nested folder and link")
}

#if os(macOS)
do {
    let input = root.appendingPathComponent("many-input")
    let output = root.appendingPathComponent("many-output")
    try fm.createDirectory(at: input, withIntermediateDirectories: false)
    for i in 0..<512 {
        try Data(repeating: UInt8(truncatingIfNeeded: i), count: 4096).write(to: input.appendingPathComponent(String(i)))
    }
    var proof: Data?, first: TimeInterval?, planned = 0
    let start = ProcessInfo.processInfo.systemUptime
    let stage = try DurableTreeTransfer.create(source: input, destination: output, move: false, replace: false,
        freshCopyProof: { proof = $0 }, earlyProgress: { _ in
            if first == nil {
                require(planned == 0, "waited for inventory")
                first = ProcessInfo.processInfo.systemUptime - start
            }
        }, planningProgress: { planned = $0 })
    let result = try DurableTreeTransfer.resume(stage, freshCopyProof: proof)
    require(result.state == .completed && first != nil && planned == 512, "incomplete folder")
    for i in 0..<512 {
        checked(try Data(contentsOf: output.appendingPathComponent(String(i))) ==
            Data(repeating: UInt8(truncatingIfNeeded: i), count: 4096), "wrong output")
    }
    print("PASS APFS 512 files first clone ms", Int(first! * 1000), "total including verification ms",
          Int((ProcessInfo.processInfo.systemUptime - start) * 1000))
}
#endif
