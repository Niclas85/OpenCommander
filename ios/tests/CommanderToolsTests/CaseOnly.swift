import Foundation
import Darwin

// Own local fixtures only. Exercise the same planner, journal, cold import and
// Undo used by the GUI, rather than only the lower-level rename syscall.
@main struct BatchCaseOnlyTests {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: message, code: 1) }
    }
    static func main() {
        if CommandLine.arguments.count == 4 && CommandLine.arguments[1] == "crash-child" {
            do {
                let area = URL(fileURLWithPath: CommandLine.arguments[2])
                guard area.path.hasPrefix("/private/tmp/OpenCommander-BatchCase-"), let id = UUID(uuidString: CommandLine.arguments[3]) else { exit(96) }
                let journal = try CommanderRenameJournal(root: area.appendingPathComponent("journal"), id: id)
                let plan = try CommanderTools.renamePlan([area.appendingPathComponent("Upper")], rule: .init(pattern: "upper"))
                _ = try CommanderTools.rename(plan, cancel: FileOperationCancellation(), journal: journal, move: { a, b in
                    try SafeFileOperations.renameEntry(a, to: b)
                    Darwin.kill(getpid(), SIGKILL); _exit(99)
                })
            } catch { exit(98) }
            exit(97)
        }
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-BatchCase-" + UUID().uuidString)
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            print("BATCH_CASE_FIXTURE " + root.path)
            let source = root.appendingPathComponent("Mixed.txt"), target = root.appendingPathComponent("mixed.txt")
            let bytes = Data("own batch case-only bytes\n".utf8)
            try bytes.write(to: source)
            var renameChecks = 0
            do {
                try SafeFileOperations.renameEntry(source, to: target, checkCancellation: {
                    renameChecks += 1
                    if renameChecks == 2 { throw CocoaError(.userCancelled) }
                })
                throw NSError(domain: "Cancellation was not checked before publication", code: 1)
            } catch let error as CocoaError where error.code == .userCancelled {
                try require(try CommanderTools.hasStoredName(source) && !CommanderTools.hasStoredName(target),
                            "Cancellation at publication changed a name")
                try require(try Data(contentsOf: source) == bytes, "Cancellation changed source bytes")
            }
            print("PASS cancellation before rename publication preserves original name and bytes")
            print("HOST_CASE_ALIAS \(SafeFileOperations.exists(target))")
            let plan = try CommanderTools.renamePlan([source], rule: .init(pattern: "mixed.txt"))
            let journalRoot = root.appendingPathComponent("Journals")
            let journal = try CommanderRenameJournal(root: journalRoot)
            let records = try CommanderTools.rename(plan, cancel: FileOperationCancellation(), journal: journal)
            let names = try fm.contentsOfDirectory(atPath: root.path)
            try require(records.count == 1 && names.contains("mixed.txt") && !names.contains("Mixed.txt"), "Batch case rename lost the requested actual spelling")
            let recovered = try CommanderRenameJournal.recovery(root: journalRoot)
            try require(recovered.records.count == 1, "Cold journal import lost committed case-only rename behind its source-path alias")
            let record = try JSONDecoder().decode(FileUndoRecord.self, from: JSONEncoder().encode(recovered.records[0]))
            try record.undo(move: true, didRestore: { try journal.finish(record) })
            let restored = try fm.contentsOfDirectory(atPath: root.path)
            try require(restored.contains("Mixed.txt") && !restored.contains("mixed.txt") && (try Data(contentsOf: source)) == bytes, "Cold case-only Undo lost exact original name/bytes")
            try require(try CommanderRenameJournal.recovery(root: journalRoot).records.isEmpty, "Finished case-only entry reappeared after Undo")
            print("PASS batch case-only plan, atomic rename, durable cold import and original-name Undo")
            for kind in ["file", "folder", "link"] {
                let area = root.appendingPathComponent(kind)
                try fm.createDirectory(at: area, withIntermediateDirectories: false)
                let original = area.appendingPathComponent("Upper"), renamed = area.appendingPathComponent("upper")
                if kind == "folder" {
                    try fm.createDirectory(at: original, withIntermediateDirectories: false)
                    try bytes.write(to: original.appendingPathComponent("child"))
                } else if kind == "link" {
                    try fm.createSymbolicLink(atPath: original.path, withDestinationPath: "missing-own-target")
                } else { try bytes.write(to: original) }
                let crashJournal = try CommanderRenameJournal(root: area.appendingPathComponent("journal"))
                let child = Process()
                child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
                child.arguments = ["crash-child", area.path, crashJournal.id.uuidString]
                try child.run(); child.waitUntilExit()
                try require(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "actual SIGKILL boundary missing")
                let imported = try CommanderRenameJournal.recovery(root: area.appendingPathComponent("journal"))
                try require(imported.records.count == 1 && (try CommanderTools.hasStoredName(renamed)), "Crash recovery lost case-only mutation")
                try imported.records[0].undo(move: true, didRestore: { try crashJournal.finish(imported.records[0]) })
                try require(try CommanderTools.hasStoredName(original), "Crash Undo did not restore exact spelling")
                if kind == "folder" { try require(try Data(contentsOf: original.appendingPathComponent("child")) == bytes, "Folder child changed") }
                else if kind == "link" { try require(try fm.destinationOfSymbolicLink(atPath: original.path) == "missing-own-target", "Link target changed") }
                else { try require(try Data(contentsOf: original) == bytes, "File bytes changed") }
                print("PASS batch case-only \(kind) actual SIGKILL before commit, cold recovery and exact Undo")
            }
            let pendingArea = root.appendingPathComponent("pending")
            try fm.createDirectory(at: pendingArea, withIntermediateDirectories: false)
            let pendingSource = pendingArea.appendingPathComponent("Before.txt")
            try bytes.write(to: pendingSource)
            let pendingJournal = try CommanderRenameJournal(root: pendingArea.appendingPathComponent("journal"))
            let pendingPlan = try CommanderTools.renamePlan([pendingSource], rule: .init(pattern: "before.txt"))
            _ = try pendingJournal.prepare(pendingPlan[0])
            try require(try CommanderRenameJournal.recovery(root: pendingArea.appendingPathComponent("journal")).records.isEmpty, "Unexecuted case intent imported as mutation")
            try require(try CommanderTools.hasStoredName(pendingSource), "Unexecuted case intent touched source")
            // Simulate a completed atomic rename before its commit marker.
            try SafeFileOperations.renameEntry(pendingPlan[0].source, to: pendingPlan[0].destination)
            let foreignBytes = Data("external replacement bytes".utf8)
            try foreignBytes.write(to: pendingPlan[0].destination)
            let changedRecovery = try CommanderRenameJournal.recovery(root: pendingArea.appendingPathComponent("journal"))
            try require(changedRecovery.records.count == 1, "Changed target intent should remain inspectable")
            var rejected = false
            do { try changedRecovery.records[0].undo(move: true) } catch { rejected = true }
            try require(rejected && (try CommanderTools.hasStoredName(pendingPlan[0].destination)), "Changed target was renamed as original")
            try require(try Data(contentsOf: pendingPlan[0].destination) == foreignBytes, "Changed target bytes lost")
            print("PASS case-only unexecuted durable intent ignored; changed target recovery and Undo safely refused")
            let hardlink = root.appendingPathComponent("Foreign.txt")
            try fm.linkItem(at: source, to: hardlink)
            var refused = false
            do { _ = try CommanderTools.renamePlan([source], rule: .init(pattern: "Foreign.txt")) }
            catch { refused = true }
            try require(refused, "Foreign hardlink wrongly accepted")
            try require(try Data(contentsOf: source) == bytes && Data(contentsOf: hardlink) == bytes, "Collision changed source/destination")
            print("PASS batch foreign hardlink collision preserves both names and bytes")

        } catch {
            fputs("FAIL batch case-only \(error); own fixture \(root.path)\n", stderr)
            exit(1)
        }
    }
}
