import Foundation
import Darwin

private struct Failure: Error { let text: String }
@MainActor private func check(_ value: @autoclosure () throws -> Bool, _ text: String) throws { if try !value() { throw Failure(text: text) } }
@MainActor private func rejects(_ body: () throws -> Void, _ text: String) throws { do { try body() } catch { return }; throw Failure(text: text) }
@MainActor private func operation(_ source: String = "synthetic:/source") -> OperationType {
    .cloud(record: .init(action: "copy", source: source, destination: "synthetic:/destination", actionKey: "copy"))
}
@main private struct Main {
    @MainActor static func main() async {
        setbuf(stdout, nil)
        do {
            if CommandLine.arguments.count == 4 && ["--child-undo-replace", "--child-undo-move-replace"].contains(CommandLine.arguments[1]) {
                let root = URL(fileURLWithPath: CommandLine.arguments[2])
                let phase = CommandLine.arguments[3]
                guard root.path.hasPrefix("/private/tmp/OpenCommander-HistoryStore-"),
                      ["displaced", "source-restored", "restored"].contains(phase) else { throw Failure(text: "invalid isolated Undo child") }
                let store = try CommanderHistoryStore(directory: root.appendingPathComponent("store"))
                let saved = try store.snapshot()
                let move = CommandLine.arguments[1] == "--child-undo-move-replace"
                let files: [FileUndoRecord]
                switch saved.history.first {
                case .copy(let records) where !move: files = records
                case .move(let records) where move: files = records
                default: throw Failure(text: "missing isolated Undo record")
                }
                for (index, record) in files.reversed().enumerated() {
                    try record.undo(move: move, checkCancellation: {
                        guard index == files.count - 1 else { return }
                        let target = try? Data(contentsOf: record.destination)
                        let source = try? Data(contentsOf: record.source)
                        let atBoundary = phase == "restored" ? target == Data("previous".utf8) :
                            target == nil && (phase != "source-restored" || source == Data("newer".utf8))
                        guard atBoundary else { return }
                        try Data(phase.utf8).write(to: root.appendingPathComponent("killed-at.txt"), options: .atomic)
                        guard kill(getpid(), SIGKILL) == 0 else { _exit(98) }
                        while true { pause() }
                    }, persistReplacementUndo: {
                        try store.replace(history: saved.history, transferIDs: saved.transferIDs)
                    })
                }
                throw Failure(text: "Undo child did not reach crash boundary")
            }
            if CommandLine.arguments.count == 4 && ["--child", "--child-local"].contains(CommandLine.arguments[1]) {
                let root = URL(fileURLWithPath: CommandLine.arguments[2]), phase = CommandLine.arguments[3]
                guard root.path.hasPrefix("/private/tmp/OpenCommander-HistoryStore-"), ["file-synced", "published", "directory-synced"].contains(phase) else { throw Failure(text: "invalid isolated child") }
                let operations = try JSONDecoder().decode([OperationType].self, from: Data(contentsOf: root.appendingPathComponent("operations.json")))
                let id = try JSONDecoder().decode(UUID.self, from: Data(contentsOf: root.appendingPathComponent("id.json")))
                var armed = false
                let store = try CommanderHistoryStore(directory: root.appendingPathComponent("store"), checkpoint: { event in
                    if armed && event == phase {
                        try Data(event.utf8).write(to: root.appendingPathComponent("killed-at.txt"), options: .atomic)
                        guard kill(getpid(), SIGKILL) == 0 else { _exit(98) }
                        // Wait for the actual signal, never race it with a
                        // normal exit that could invalidate crash evidence.
                        while true { pause() }
                    }
                })
                armed = true
                if CommandLine.arguments[1] == "--child-local" {
                    guard operations.count == 1 else { throw Failure(text: "invalid local crash operation") }
                    _ = try store.acceptLocal(id: id, operation: operations[0])
                } else { _ = try store.acceptCloud(id: id, operations: operations) }
                throw Failure(text: "child did not reach crash boundary")
            }
            try run()
        } catch { fputs("FAIL \(error)\n", stderr); exit(1) }
    }
    @MainActor static func run() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-HistoryStore-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        print("HISTORY_STORE_FIXTURE \(root.path)")
        var passed = 0
        func pass(_ text: String) { passed += 1; print("PASS " + text) }
        do {
            let path = root.appendingPathComponent("verified-session-removal")
            let store = try CommanderPrivateStore(path), expected = Data("owned inactive session metadata".utf8)
            try store.write(expected, name: "session.json", maximum: 1024)
            try store.validateRoot()
            try store.removeMatching("session.json", data: expected, maximum: 1024)
            try check(try store.read("session.json", maximum: 1024) == nil, "verified metadata remained")
            try store.removeMatching("session.json", data: expected, maximum: 1024)
            try rejects({ try store.removeMatching("store.lock", data: expected, maximum: 1024) }, "store lock was eligible for removal")
            pass("verified private metadata retirement is fsynced/idempotent and cannot remove its lock")
        }
        for collision in [false, true] {
            let path = root.appendingPathComponent(collision ? "session-retire-collision" : "session-retire-swap")
            let expected = Data("expected session".utf8), foreign = Data("foreign replacement".utf8), occupant = Data("new occupied name".utf8)
            var armed = false
            let store = try CommanderPrivateStore(path, checkpoint: { phase in
                if armed && phase == "remove-validated" {
                    try foreign.write(to: path.appendingPathComponent("session.json"), options: .atomic)
                    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.appendingPathComponent("session.json").path)
                }
                if armed && collision && phase == "remove-claimed" {
                    try occupant.write(to: path.appendingPathComponent("session.json"), options: .withoutOverwriting)
                    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.appendingPathComponent("session.json").path)
                }
            })
            try store.write(expected, name: "session.json", maximum: 1024); armed = true
            try rejects({ try store.removeMatching("session.json", data: expected, maximum: 1024) }, "concurrent foreign session metadata removed")
            try check(try store.read("session.json", maximum: 1024) == (collision ? occupant : foreign), "private metadata rollback overwrote another object")
            let retired = try fm.contentsOfDirectory(at: path, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix(".retired-") }
            try check(retired.count == (collision ? 1 : 0), "foreign claimed metadata was lost")
            if let retained = retired.first { try check(try Data(contentsOf: retained) == foreign, "retained foreign metadata changed") }
            pass("private metadata removal refuses raced replacement; " + (collision ? "occupied original and foreign recovery both preserved" : "foreign original restored without overwrite"))
        }
        do {
            let path = root.appendingPathComponent("session-retire-link"), outside = root.appendingPathComponent("session-outside")
            let original = Data("outside must remain exact".utf8)
            try original.write(to: outside)
            let store = try CommanderPrivateStore(path)
            try fm.createSymbolicLink(at: path.appendingPathComponent("session.json"), withDestinationURL: outside)
            try rejects({ try store.removeMatching("session.json", data: original, maximum: 1024) }, "linked metadata was followed or removed")
            try check(try Data(contentsOf: outside) == original && fm.destinationOfSymbolicLink(atPath: path.appendingPathComponent("session.json").path) == outside.path, "outside or symlink changed")
            pass("private metadata removal refuses symlinks before mutation; outside data unchanged")
        }
        do {
            let path = root.appendingPathComponent("invalid-legacy")
            let invalid = Data("{broken".utf8)
            let validOld = try JSONEncoder().encode([operation()])
            try rejects({ _ = try CommanderHistoryStore.legacySnapshot(v2: invalid, v1: validOld) }, "corrupt v2 downgraded to v1")
            try rejects({ _ = try CommanderHistoryStore.legacySnapshot(v2: nil, v1: invalid) }, "corrupt v1 became empty history")
            try rejects({ _ = try CommanderHistoryStore(directory: path, migrationLoader: {
                try CommanderHistoryStore.legacySnapshot(v2: invalid, v1: validOld)
            }) }, "invalid import created a durable store")
            try check(!fm.fileExists(atPath: path.appendingPathComponent("history-v1.json").path), "failed migration published an envelope")
            var initial: CommanderHistoryStore? = try .init(directory: path, migration: .init(history: [operation()], transferIDs: []))
            initial = nil
            let reopened = try CommanderHistoryStore(directory: path, migrationLoader: { throw Failure(text: "must not read stale legacy") })
            try check(try reopened.snapshot().history.count == 1, "canonical history lost to invalid legacy")
            try check(try CommanderHistoryStore.legacySnapshot(v2: nil, v1: validOld).history.count == 1, "valid v1 migration failed")
            pass("invalid legacy import fails without publishing; no corrupt-v2 downgrade; existing durable history ignores stale migration")
        }
        do {
            let home = root.appendingPathComponent("synthetic-home"), fixture = root.appendingPathComponent("synthetic-fixture")
            let production = CommanderDesktopDataDirectory.root(home: home, bundleIdentifier: "com.github.niklaus85.OpenCommander", fixture: fixture)
            let test = CommanderDesktopDataDirectory.root(home: home, bundleIdentifier: "com.github.niklaus85.OpenCommander.MacUITests", fixture: nil)
            let configured = CommanderDesktopDataDirectory.root(home: home, bundleIdentifier: "com.github.niklaus85.OpenCommander.MacUITests", fixture: fixture)
            try check(production != fixture && production.lastPathComponent == "OpenCommander", "production adopted test root")
            try check(test != production && test.lastPathComponent == "MacUITests", "missing fixture pollutes production data")
            try check(configured == fixture, "valid isolated fixture not retained")
            pass("test host without fixture isolates History/queue/rename data; production never adopts test fixture")
        }
        do {
            let path = root.appendingPathComponent("local-receipt"), id = UUID(), original = operation("synthetic:/local-receipt")
            var store: CommanderHistoryStore? = try .init(directory: path)
            _ = try store!.acceptLocal(id: id, operation: original)
            try check(try store!.snapshot().history.count == 1 && store!.snapshot().transferIDs == [id], "local row and completion ID not committed together")
            _ = try store!.acceptLocal(id: id, operation: original)
            try check(try store!.snapshot().history.count == 1, "same local receipt duplicated History")
            try rejects({ _ = try store!.acceptLocal(id: id, operation: operation("synthetic:/changed")) }, "changed local receipt accepted")
            try store!.replace(history: [], transferIDs: [id]); store = nil
            let reopened = try CommanderHistoryStore(directory: path)
            _ = try reopened.acceptLocal(id: id, operation: original)
            try check(try reopened.snapshot().history.isEmpty && reopened.snapshot().transferIDs == [id], "removed/undone local row resurrected after restart")
            _ = try reopened.acceptCloud(id: id, operations: [operation("synthetic:/same-UUID-cloud")])
            try check(try reopened.snapshot().history.count == 1, "cloud receipt collided with same-UUID local receipt")
            pass("local receipt, row and completion ID fsync atomically; duplicate/change/reopen/Undo dedup and same-UUID cloud isolation")
        }
        do {
            let path = root.appendingPathComponent("deletion-batches"), batch = UUID(), firstID = UUID(), secondID = UUID()
            func deletion(_ name: String, group: UUID? = batch, system: Bool? = false) -> OperationType {
                .delete(files: [FileUndoRecord(source: root.appendingPathComponent("original-" + name),
                    destination: root.appendingPathComponent("recovery-" + name), replacedBackup: nil,
                    deletionBatchID: group, deletionToSystemTrash: group == nil ? nil : system)])
            }
            let first = deletion("one"), second = deletion("two")
            var store: CommanderHistoryStore? = try .init(directory: path)
            _ = try store!.acceptLocal(id: firstID, operation: first)
            _ = try store!.acceptLocal(id: UUID(), operation: operation("synthetic:/interleaved"))
            _ = try store!.acceptLocal(id: secondID, operation: second)
            var result = try store!.snapshot()
            guard case .delete(let records) = result.history.first else { throw Failure(text: "missing deletion group") }
            try check(result.history.count == 2 && records.count == 2, "interleaved batch became separate or unrelated actions")
            try rejects({ _ = try store!.acceptLocal(id: UUID(), operation: first) }, "duplicate source merged under another receipt")
            try rejects({ _ = try store!.acceptLocal(id: UUID(), operation: deletion("system", system: true)) }, "system and private Trash merged")
            try rejects({ _ = try store!.acceptLocal(id: UUID(), operation: deletion("missing-origin", system: nil)) }, "ambiguous removal origin admitted")
            _ = try store!.acceptLocal(id: firstID, operation: first)
            store = nil; store = try .init(directory: path)
            result = try store!.snapshot()
            guard case .delete(let cold) = result.history.first else { throw Failure(text: "batch lost on reopen") }
            try check(cold.count == 2 && cold.allSatisfy { $0.deletionBatchID == batch && $0.deletionToSystemTrash == false }, "batch identity/origin lost after restart")
            // Simulate a partial restore: retain only the member that still
            // needs recovery. A replay must not resurrect the restored member.
            try store!.replace(history: [.delete(files: [cold[1]])], transferIDs: result.transferIDs)
            _ = try store!.acceptLocal(id: firstID, operation: first)
            guard case .delete(let remaining) = try store!.snapshot().history.first else { throw Failure(text: "remaining member missing") }
            try check(remaining.count == 1 && remaining[0].source == cold[1].source, "receipt replay resurrected restored member")
            try store!.replace(history: [], transferIDs: result.transferIDs)
            store = nil; store = try .init(directory: path)
            _ = try store!.acceptLocal(id: secondID, operation: second)
            try check(try store!.snapshot().history.isEmpty, "cold replay resurrected fully restored batch")
            _ = try store!.acceptLocal(id: UUID(), operation: deletion("late"))
            _ = try store!.acceptLocal(id: UUID(), operation: deletion("legacy", group: nil))
            try check(try store!.snapshot().history.count == 2, "late member and legacy ungrouped removal conflated")
            pass("removal batches persist across interleaved jobs/reopen; origin and duplicate guards; partial/full Undo replay never resurrects members")
        }
        do {
            let area = root.appendingPathComponent("private-restore"), batch = UUID()
            try fm.createDirectory(at: area, withIntermediateDirectories: false)
            var records: [FileUndoRecord] = []
            for name in ["Erste Grüße.txt", "Zweite.txt"] {
                let source = area.appendingPathComponent(name), recovery = area.appendingPathComponent("retained-" + name)
                try Data(("exact original " + name).utf8).write(to: source, options: .withoutOverwriting)
                try fm.moveItem(at: source, to: recovery)
                records.append(FileUndoRecord(source: source, destination: recovery, replacedBackup: nil,
                    deletionBatchID: batch, deletionToSystemTrash: false))
            }
            var store: CommanderHistoryStore? = try .init(directory: area.appendingPathComponent("store"))
            for record in records { _ = try store!.acceptLocal(id: UUID(), operation: .delete(files: [record])) }
            store = nil; store = try .init(directory: area.appendingPathComponent("store"))
            guard case .delete(let cold) = try store!.snapshot().history.first else { throw Failure(text: "missing cold recovery action") }
            let newer = Data("newer occupant must survive".utf8)
            try newer.write(to: cold[0].source, options: .withoutOverwriting)
            try rejects({ try cold[0].undo(move: true) }, "restore overwrote newly occupied original")
            try check(try Data(contentsOf: cold[0].source) == newer && Data(contentsOf: cold[0].destination) == Data(("exact original " + cold[0].source.lastPathComponent.precomposedStringWithCanonicalMapping).utf8), "restore collision changed original or recovery")
            // Only our synthetic blocker is moved aside; no Trash is inspected.
            try fm.moveItem(at: cold[0].source, to: area.appendingPathComponent("saved-newer"))
            for record in cold.reversed() { try record.undo(move: true) }
            for record in cold { try check(try Data(contentsOf: record.source) == Data(("exact original " + record.source.lastPathComponent.precomposedStringWithCanonicalMapping).utf8), "whole batch restore changed bytes") }
            try check(cold.allSatisfy(\.completed), "whole removal batch not marked restored")
            pass("cold private multi-file recovery restores exact Unicode names/bytes; occupied original preserved and retry succeeds without system Trash")
        }
        do {
            let path = root.appendingPathComponent("migration"), localID = UUID(), cloudID = UUID(), original = operation()
            var store: CommanderHistoryStore? = try .init(directory: path, migration: .init(history: [original], transferIDs: [localID]))
            let addition = [operation("synthetic:/new")]
            var result = try store!.acceptCloud(id: cloudID, operations: addition)
            try check(result.history.count == 2 && result.transferIDs == [localID], "legacy history/IDs not retained")
            result = try store!.acceptCloud(id: cloudID, operations: addition)
            try check(result.history.count == 2, "same receipt appended twice")
            store = nil
            store = try .init(directory: path, migration: .init(history: [operation("ignored migration")], transferIDs: []))
            result = try store!.acceptCloud(id: cloudID, operations: addition)
            try check(result.history.count == 2 && result.transferIDs == [localID], "reopen replayed cloud or reimported migration")
            try rejects({ _ = try store!.acceptCloud(id: cloudID, operations: [operation("different receipt")]) }, "same UUID accepted different receipt")
            try store!.replace(history: [], transferIDs: [localID])
            try check(try store!.acceptCloud(id: cloudID, operations: addition).history.isEmpty, "Undo/removed row resurrected on receipt retry")
            pass("migration retains history/local IDs; cloud receipt once across reopen; conflicting receipt rejected; removed rows never resurrect")
        }
        do {
            let source = root.appendingPathComponent("source.txt"), target = root.appendingPathComponent("target.txt")
            try Data("own source".utf8).write(to: source); try Data("own target".utf8).write(to: target)
            let record = FileUndoRecord(source: source, destination: target, replacedBackup: nil)
            let store = try CommanderHistoryStore(directory: root.appendingPathComponent("mutable"), migration: .init(history: [.copy(files: [record])], transferIDs: []))
            record.setHistoryError(POSIXError(.ENOSPC))
            guard case .copy(let saved) = try store.snapshot().history[0] else { throw Failure(text: "wrong migrated record") }
            try check(saved[0].historyErrorMessage == nil, "external mutable Undo object changed committed state")
            saved[0].setHistoryError(POSIXError(.EACCES))
            guard case .copy(let again) = try store.snapshot().history[0] else { throw Failure(text: "wrong snapshot") }
            try check(again[0].historyErrorMessage == nil, "snapshot retained shared mutable record")
            pass("committed state and returned snapshots do not alias mutable Undo record objects")
        }
        for afterPublication in [false, true] {
            let path = root.appendingPathComponent(afterPublication ? "undo-after-publication" : "undo-before-publication")
            try fm.createDirectory(at: path, withIntermediateDirectories: false)
            let source = path.appendingPathComponent("source.bin")
            let destination = path.appendingPathComponent("destination.bin")
            let backup = path.appendingPathComponent("original.bin")
            let oldBytes = Data(repeating: 0x38, count: 3 * 1024 * 1024)
            let newBytes = Data(repeating: 0xA7, count: oldBytes.count)
            try oldBytes.write(to: backup)
            try newBytes.write(to: source)
            try newBytes.write(to: destination)
            let receipt = UUID()
            let historyPath = path.appendingPathComponent("store")
            let original = OperationType.copy(files: [FileUndoRecord(source: source, destination: destination, replacedBackup: backup)])
            do {
                let store = try CommanderHistoryStore(directory: historyPath)
                let accepted = try store.acceptLocal(id: receipt, operation: original)
                guard case .copy(let records) = accepted.history.first, let record = records.first else {
                    throw Failure(text: "missing replacement Undo")
                }
                do {
                    try record.undo(move: false, checkCancellation: {
                        if afterPublication {
                            if fm.fileExists(atPath: destination.path), try Data(contentsOf: destination) == oldBytes {
                                throw CocoaError(.userCancelled)
                            }
                        } else if !fm.fileExists(atPath: destination.path) {
                            throw CocoaError(.userCancelled)
                        }
                    })
                    throw Failure(text: "expected replacement Undo cancellation")
                } catch let error as CocoaError where error.code == .userCancelled {
                    try check(!record.completed, "cancelled replacement reported complete")
                    record.setHistoryError(error)
                    try store.replace(history: accepted.history, transferIDs: accepted.transferIDs)
                }
            }
            let reopened = try CommanderHistoryStore(directory: historyPath)
            let saved = try reopened.snapshot()
            guard case .copy(let records) = saved.history.first, let retry = records.first else {
                throw Failure(text: "cancelled replacement missing from reopened history")
            }
            try check(saved.history.count == 1 && records.count == 1 && saved.transferIDs == [receipt],
                      "partial replacement lost the original history receipt")
            try check(!retry.completed && retry.historyErrorMessage == L10n.get("history_error_cancelled"),
                      "reopened history lost the cancellation state")
            try check(try Data(contentsOf: source) == newBytes && Data(contentsOf: backup) == oldBytes,
                      "cancellation changed the local source or recovery backup")
            if afterPublication {
                try check(try Data(contentsOf: destination) == oldBytes, "published recovery changed before retry")
            } else {
                try check(!fm.fileExists(atPath: destination.path), "cancel before restoration published a destination")
                let occupant = Data("independent destination".utf8)
                try occupant.write(to: destination, options: .withoutOverwriting)
                try rejects({ try retry.undo(move: false) }, "retry overwrote an independently recreated destination")
                try check(try Data(contentsOf: destination) == occupant, "retry changed the independent destination")
                try fm.removeItem(at: destination)
            }
            try retry.undo(move: false)
            try check(retry.completed && (try Data(contentsOf: destination)) == oldBytes,
                      "reopened replacement Undo did not restore the exact original")
            try check(try Data(contentsOf: source) == newBytes && Data(contentsOf: backup) == oldBytes,
                      "completed Undo changed the local source or recovery backup")
            try reopened.replace(history: [], transferIDs: saved.transferIDs)
            try check(try reopened.acceptLocal(id: receipt, operation: original).history.isEmpty,
                      "replay resurrected completed replacement Undo")
            pass("replacement Undo cancellation " + (afterPublication ? "after restore publication" : "before restore publication") +
                " survives durable History reopen, exact retry and receipt replay")
        }
        for phase in ["displaced", "restored"] {
            let path = URL(fileURLWithPath: "/private/tmp/OpenCommander-HistoryStore-" + UUID().uuidString)
            try fm.createDirectory(at: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let source = path.appendingPathComponent("source.bin")
            let target = path.appendingPathComponent("target.bin")
            let backup = path.appendingPathComponent("backup.bin")
            let previous = Data("previous".utf8), newer = Data("newer".utf8)
            try previous.write(to: backup)
            try newer.write(to: source)
            try newer.write(to: target)
            let receipt = UUID()
            let storePath = path.appendingPathComponent("store")
            let operation = OperationType.copy(files: [FileUndoRecord(source: source, destination: target, replacedBackup: backup)])
            do { _ = try CommanderHistoryStore(directory: storePath).acceptLocal(id: receipt, operation: operation) }
            let child = Process()
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            child.arguments = ["--child-undo-replace", path.path, phase]
            try child.run(); child.waitUntilExit()
            try check(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "Undo child not actually killed")
            try check(try String(contentsOf: path.appendingPathComponent("killed-at.txt"), encoding: .utf8) == phase,
                      "Wrong Undo crash boundary")
            if phase == "restored" {
                // An older checkpoint recorded only device and inode for the
                // private directories. Reopen that encoding in the same mount.
                let history = storePath.appendingPathComponent("history-v1.json")
                guard var envelope = try JSONSerialization.jsonObject(with: Data(contentsOf: history)) as? [String: Any],
                      var rows = envelope["history"] as? [[String: Any]], rows.count == 1,
                      var copy = rows[0]["copy"] as? [String: Any],
                      var files = copy["files"] as? [[String: Any]], files.count == 1,
                      var checkpoint = files[0]["localReplacementUndo"] as? [String: Any] else {
                    throw Failure(text: "Could not find the archived Undo intent")
                }
                checkpoint.removeValue(forKey: "destinationParent")
                for field in ["stage", "recovery"] {
                    guard var directory = checkpoint[field] as? [String: Any] else {
                        throw Failure(text: "Could not find the archived directory identity")
                    }
                    for key in ["volume", "birthSeconds", "birthNanoseconds"] { directory.removeValue(forKey: key) }
                    checkpoint[field] = directory
                }
                files[0]["localReplacementUndo"] = checkpoint
                copy["files"] = files
                rows[0]["copy"] = copy
                envelope["history"] = rows
                try JSONSerialization.data(withJSONObject: envelope).write(to: history, options: .atomic)
            }
            let store = try CommanderHistoryStore(directory: storePath)
            let saved = try store.snapshot()
            guard case .copy(let records) = saved.history.first, let record = records.first else {
                throw Failure(text: "Undo entry lost after process death")
            }
            try check(saved.transferIDs == [receipt], "Undo crash lost the receipt ID")
            let displacedRestore = path.appendingPathComponent("independent-restored-location")
            if phase == "restored" { try fm.moveItem(at: target, to: displacedRestore) }
            try previous.write(to: target, options: .withoutOverwriting)
            let foreignInode = try fm.attributesOfItem(atPath: target.path)[.systemFileNumber] as? NSNumber
            func undo() throws {
                try record.undo(move: false, persistReplacementUndo: {
                    try store.replace(history: saved.history, transferIDs: saved.transferIDs)
                })
            }
            try rejects({ try undo() }, "interrupted Undo accepted a replacement with identical bytes")
            try check(!record.completed && Data(contentsOf: target) == previous &&
                      (try fm.attributesOfItem(atPath: target.path)[.systemFileNumber] as? NSNumber) == foreignInode,
                      "interrupted Undo modified the occupant")
            try fm.removeItem(at: target)
            if phase == "restored" { try fm.moveItem(at: displacedRestore, to: target) }
            try undo()
            try check(record.completed && Data(contentsOf: target) == previous && Data(contentsOf: source) == newer &&
                      Data(contentsOf: backup) == previous, "Undo retry did not recover exact bytes")
            let recovery = try fm.contentsOfDirectory(at: path, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(".OpenCommanderUndo-") }
            try check(recovery.count == 1 && Data(contentsOf: recovery[0].appendingPathComponent("target.bin")) == newer,
                      "Undo retry lost or duplicated the displaced file")
            try store.replace(history: [], transferIDs: saved.transferIDs)
            try check(try store.acceptLocal(id: receipt, operation: operation).history.isEmpty, "Undo receipt replay resurrected the record")
            pass("actual process death with target " + phase + " resumes exact replacement Undo")
        }
        for (phase, quarantined) in [("displaced", false), ("displaced", true), ("source-restored", true), ("restored", true)] {
            let path = URL(fileURLWithPath: "/private/tmp/OpenCommander-HistoryStore-" + UUID().uuidString)
            try fm.createDirectory(at: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let previous = Data("previous".utf8), newer = Data("newer".utf8)
            var records: [FileUndoRecord] = []
            for index in 0..<2 {
                let directory = path.appendingPathComponent(String(index))
                try fm.createDirectory(at: directory, withIntermediateDirectories: false)
                let origin = directory.appendingPathComponent("different-source-name.bin")
                let target = directory.appendingPathComponent("target.bin")
                let backup = directory.appendingPathComponent("backup.bin")
                let quarantine = quarantined ? directory.appendingPathComponent(".owned-retained-source") : nil
                try previous.write(to: backup)
                try newer.write(to: target)
                if let quarantine { try newer.write(to: quarantine) }
                records.append(.init(source: origin, destination: target, replacedBackup: backup, quarantinedSource: quarantine))
            }
            let receipt = UUID(), storePath = path.appendingPathComponent("store")
            let operation = OperationType.move(files: records)
            do { _ = try CommanderHistoryStore(directory: storePath).acceptLocal(id: receipt, operation: operation) }
            let child = Process()
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            child.arguments = ["--child-undo-move-replace", path.path, phase]
            try child.run(); child.waitUntilExit()
            try check(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL &&
                      (try String(contentsOf: path.appendingPathComponent("killed-at.txt"), encoding: .utf8)) == phase,
                      "Move Undo did not reach the exact interruption boundary")
            let store = try CommanderHistoryStore(directory: storePath)
            let saved = try store.snapshot()
            guard case .move(let interrupted) = saved.history.first, interrupted.count == 2 else {
                throw Failure(text: "Move Undo lost the group after a crash")
            }
            try check(saved.transferIDs == [receipt], "Move Undo lost its original receipt")
            let inProgress = interrupted[0], finished = interrupted[1]
            try check(Data(contentsOf: finished.source) == newer && Data(contentsOf: finished.destination) == previous,
                      "The prior group member was not restored")
            let held = path.appendingPathComponent("held-source")
            let hasSource = fm.fileExists(atPath: inProgress.source.path)
            if hasSource { try fm.moveItem(at: inProgress.source, to: held) }
            try newer.write(to: inProgress.source, options: .withoutOverwriting)
            let foreignInode = try fm.attributesOfItem(atPath: inProgress.source.path)[.systemFileNumber] as? NSNumber
            func undoGroup() throws {
                for file in interrupted.reversed() {
                    try file.undo(move: true, persistReplacementUndo: {
                        try store.replace(history: saved.history, transferIDs: saved.transferIDs)
                    })
                }
            }
            try rejects({ try undoGroup() }, "Move Undo accepted an identical foreign file at the source path")
            try check((try fm.attributesOfItem(atPath: inProgress.source.path)[.systemFileNumber] as? NSNumber) == foreignInode &&
                      Data(contentsOf: inProgress.source) == newer, "Move Undo touched the occupied source")
            try fm.removeItem(at: inProgress.source)
            if hasSource { try fm.moveItem(at: held, to: inProgress.source) }
            try undoGroup()
            for file in interrupted {
                try check(file.completed && Data(contentsOf: file.source) == newer && Data(contentsOf: file.destination) == previous &&
                          Data(contentsOf: file.replacedBackup!) == previous, "Move Undo did not restore both exact versions")
                if let quarantine = file.quarantinedSource {
                    try check(!fm.fileExists(atPath: quarantine.path), "Move Undo duplicated the retained source")
                }
            }
            try store.replace(history: [], transferIDs: saved.transferIDs)
            try check(try store.acceptLocal(id: receipt, operation: operation).history.isEmpty, "Move Undo replay resurrected the group")
            pass("actual process death at " + phase + " recovers every member of a replacement move")
        }
        for phase in ["file-synced", "published", "directory-synced"] {
            let path = root.appendingPathComponent("failure-" + phase), id = UUID(), operations = [operation()]
            var armed = false
            var store: CommanderHistoryStore? = try .init(directory: path, checkpoint: { event in
                if armed && event == phase { armed = false; throw POSIXError(.ENOSPC) }
            })
            armed = true
            try rejects({ _ = try store!.acceptCloud(id: id, operations: operations) }, "write failure not reported")
            try check(!store!.unavailable, "reconcilable post-write failure disabled store")
            let before = try store!.snapshot().history.count
            try check(before == (phase == "file-synced" ? 0 : 1), "post-error baseline does not match actual published envelope")
            try check(try store!.hasCloudCommit(id) == (before == 1), "uncertain commit used the wrong cleanup authority")
            try check(try store!.acceptCloud(id: id, operations: operations).history.count == 1, "retry duplicated uncertain commit")
            store = nil; store = try .init(directory: path)
            try check(try store!.hasCloudCommit(id) && !store!.hasCloudCommit(UUID()), "reopen lost or invented a cloud commit")
            try check(try store!.acceptCloud(id: id, operations: operations).history.count == 1, "reopen duplicated uncertain commit")
            try store!.replace(history: [], transferIDs: [])
            try check(try store!.hasCloudCommit(id), "clearing visible History removed cleanup authority")
            pass("error at " + phase + " reloads actual envelope and retry/reopen records cloud receipt exactly once")
        }
        do {
            let path = root.appendingPathComponent("private"), id = UUID()
            var store: CommanderHistoryStore? = try .init(directory: path)
            let file = path.appendingPathComponent("history-v1.json"), before = try Data(contentsOf: file)
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
            try rejects({ _ = try store!.acceptCloud(id: id, operations: [operation()]) }, "public history overwritten")
            try check(store!.unavailable && (try Data(contentsOf: file)) == before, "unreadable store not closed or overwritten")
            try rejects({ try store!.replace(history: [], transferIDs: []) }, "closed store accepted another write")
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path); store = nil
            store = try .init(directory: path)
            try check(try store!.snapshot().history.isEmpty, "corruption recovery invented history")
            pass("unsafe history permissions refuse without repair/overwrite; unreadable publication closes writes until explicit reopen")
        }
        for corruption in ["malformed", "duplicate", "proof"] {
            let path = root.appendingPathComponent("corrupt-" + corruption)
            var store: CommanderHistoryStore? = try .init(directory: path)
            let file = path.appendingPathComponent("history-v1.json"); _ = store!.unavailable; store = nil
            var json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
            if corruption == "malformed" { json["version"] = 999 }
            else {
                let entry: [String: Any] = ["id": UUID().uuidString, "proof": Data(repeating: 0, count: corruption == "proof" ? 31 : 32).base64EncodedString()]
                json["cloud"] = corruption == "duplicate" ? [entry, entry] : [entry]
            }
            try JSONSerialization.data(withJSONObject: json).write(to: file); try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            let before = try Data(contentsOf: file)
            try rejects({ _ = try CommanderHistoryStore(directory: path) }, "invalid envelope accepted: " + corruption)
            try check(try Data(contentsOf: file) == before, "invalid history overwritten")
            pass("refuses " + corruption + " completion envelope without changing original bytes")
        }
        do {
            let path = root.appendingPathComponent("name-validation"), store = try CommanderPrivateStore(path)
            for name in ["../outside", "nested/file", "..", ".", "", "bad\0name", "store.lock", ".next-forged"] {
                try rejects({ _ = try store.read(name, maximum: 1) }, "unsafe read filename accepted")
                try rejects({ try store.write(Data(), name: name, maximum: 1) }, "unsafe write filename accepted")
            }
            pass("shared private store refuses traversal, separators, empty and NUL filenames")
        }
        do {
            let sourceRoot = root.appendingPathComponent("payload-source"), cacheRoot = root.appendingPathComponent("payload-cache")
            let source = try CommanderPrivateStore(sourceRoot)
            var cache: CommanderPrivateStore? = try CommanderPrivateStore(cacheRoot)
            let bytes = Data("immutable private payload 日本語".utf8)
            try source.write(bytes, name: "payload.bin", maximum: 1024)
            let original = sourceRoot.appendingPathComponent("payload.bin")
            let linked = try cache!.linkFile("payload.bin", from: source, name: "nonce.bin")
            let originalInfo = try fm.attributesOfItem(atPath: original.path), linkedInfo = try fm.attributesOfItem(atPath: linked.path)
            try check(originalInfo[.systemFileNumber] as? NSNumber == linkedInfo[.systemFileNumber] as? NSNumber && (linkedInfo[.referenceCount] as? NSNumber)?.intValue == 2, "payload was copied or wrong inode linked")
            try check(try Data(contentsOf: linked) == bytes, "linked payload bytes changed")
            cache = nil; cache = try CommanderPrivateStore(cacheRoot)
            try check(try cache!.linkFile("payload.bin", from: source, name: "nonce.bin") == linked, "same immutable payload link was not idempotent")
            try fm.removeItem(at: linked)
            _ = try cache!.linkFile("payload.bin", from: source, name: "nonce.bin")
            let restoredInfo = try fm.attributesOfItem(atPath: linked.path)
            try check(restoredInfo[.systemFileNumber] as? NSNumber == originalInfo[.systemFileNumber] as? NSNumber, "recreated payload link changed upload-session inode")
            for relative in ["", "../outside", "/absolute", "a//b", "a/../payload.bin", "bad\0name"] {
                try rejects({ _ = try cache!.linkFile(relative, from: source, name: "rejected") }, "unsafe payload traversal accepted")
            }
            let outside = root.appendingPathComponent("payload-outside")
            try fm.createDirectory(at: outside, withIntermediateDirectories: false)
            let foreign = outside.appendingPathComponent("foreign.bin"); try bytes.write(to: foreign)
            try fm.createSymbolicLink(at: sourceRoot.appendingPathComponent("alias"), withDestinationURL: outside)
            try fm.createSymbolicLink(at: sourceRoot.appendingPathComponent("link.bin"), withDestinationURL: foreign)
            try rejects({ try source.validateDirectory("alias") }, "directory anchor followed a symlink")
            try fm.createDirectory(at: sourceRoot.appendingPathComponent("real-directory"), withIntermediateDirectories: false)
            try source.validateDirectory("real-directory")
            try rejects({ _ = try cache!.linkFile("alias/foreign.bin", from: source, name: "escaped-parent") }, "source parent symlink followed")
            try rejects({ _ = try cache!.linkFile("link.bin", from: source, name: "escaped-file") }, "source file symlink followed")
            try fm.createSymbolicLink(at: cacheRoot.appendingPathComponent("target-link"), withDestinationURL: foreign)
            try rejects({ _ = try cache!.linkFile("payload.bin", from: source, name: "target-link") }, "destination symlink accepted")
            try cache!.write(Data("keep existing".utf8), name: "occupied", maximum: 1024)
            try rejects({ _ = try cache!.linkFile("payload.bin", from: source, name: "occupied") }, "different existing payload adopted")
            try check(try cache!.read("occupied", maximum: 1024) == Data("keep existing".utf8), "existing cache entry changed")
            let savedCache = root.appendingPathComponent("saved-payload-cache")
            try fm.moveItem(at: cacheRoot, to: savedCache); try fm.createSymbolicLink(at: cacheRoot, withDestinationURL: outside)
            try rejects({ _ = try cache!.linkFile("payload.bin", from: source, name: "redirected") }, "retargeted destination store accepted")
            try check(!fm.fileExists(atPath: outside.appendingPathComponent("redirected").path), "payload written outside held cache")
            try fm.removeItem(at: cacheRoot); try fm.moveItem(at: savedCache, to: cacheRoot)
            try fm.removeItem(at: original); try bytes.write(to: original)
            try rejects({ _ = try cache!.linkFile("payload.bin", from: source, name: "nonce.bin") }, "same-byte new inode replaced frozen cache ownership")
            try check(try Data(contentsOf: linked) == bytes && Data(contentsOf: foreign) == bytes, "refusal changed retained cache or foreign source")
            let outsideInfo = try fm.attributesOfItem(atPath: foreign.path)
            try check((outsideInfo[.referenceCount] as? NSNumber)?.intValue == 1, "outside file was hardlinked")
            pass("descriptor-bound private payload links preserve bytes/inode across reopen, avoid duplicate storage and refuse traversal, symlinks, retargeting and same-byte substituted sources")
        }
        for phase in ["file-synced", "published", "directory-synced"] {
            let path = URL(fileURLWithPath: "/private/tmp/OpenCommander-HistoryStore-" + UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let id = UUID(), operations = [operation("synthetic:/killed")]
            try JSONEncoder().encode(id).write(to: path.appendingPathComponent("id.json"))
            try JSONEncoder().encode(operations).write(to: path.appendingPathComponent("operations.json"))
            let child = Process(); child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); child.arguments = ["--child", path.path, phase]
            try child.run(); child.waitUntilExit()
            try check(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "owned child not actually killed")
            try check(try String(contentsOf: path.appendingPathComponent("killed-at.txt"), encoding: .utf8) == phase, "child boundary not reached")
            let store = try CommanderHistoryStore(directory: path.appendingPathComponent("store"))
            try check(try store.snapshot().history.count == (phase == "file-synced" ? 0 : 1), "child death recovered wrong publication state")
            try check(try store.hasCloudCommit(id) == (phase != "file-synced"), "child death recovered wrong cleanup authority")
            try check(try store.acceptCloud(id: id, operations: operations).history.count == 1, "actual child death replayed committed history")
            pass("actual owned child SIGKILL at " + phase + " recovers and acknowledges the same receipt once; " + path.path)
        }
        for phase in ["file-synced", "published", "directory-synced"] {
            let path = URL(fileURLWithPath: "/private/tmp/OpenCommander-HistoryStore-" + UUID().uuidString)
            try fm.createDirectory(at: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let group = UUID(), firstID = UUID(), id = UUID()
            func member(_ name: String) -> OperationType {
                .delete(files: [FileUndoRecord(source: path.appendingPathComponent("original-" + name),
                    destination: path.appendingPathComponent("private-" + name), replacedBackup: nil,
                    deletionBatchID: group, deletionToSystemTrash: false)])
            }
            let second = member("second")
            do { let store = try CommanderHistoryStore(directory: path.appendingPathComponent("store")); _ = try store.acceptLocal(id: firstID, operation: member("first")) }
            try JSONEncoder().encode(id).write(to: path.appendingPathComponent("id.json"))
            try JSONEncoder().encode([second]).write(to: path.appendingPathComponent("operations.json"))
            let child = Process(); child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); child.arguments = ["--child-local", path.path, phase]
            try child.run(); child.waitUntilExit()
            try check(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "local group child not actually killed")
            let store = try CommanderHistoryStore(directory: path.appendingPathComponent("store"))
            let before = try store.snapshot()
            guard case .delete(let members) = before.history.first else { throw Failure(text: "crash lost first group member") }
            try check(before.history.count == 1 && members.count == (phase == "file-synced" ? 1 : 2), "crash recovered non-atomic group membership")
            try check(before.transferIDs.contains(id) == (phase != "file-synced"), "group and receipt acknowledgement diverged")
            _ = try store.acceptLocal(id: id, operation: second)
            _ = try store.acceptLocal(id: id, operation: second)
            guard case .delete(let after) = try store.snapshot().history.first else { throw Failure(text: "replay lost group") }
            try check(after.count == 2 && store.snapshot().history.count == 1, "crash replay duplicated group/member")
            pass("actual SIGKILL at " + phase + " publishes deletion group and receipt atomically; cold replay merges exactly once")
        }
        print("PASS HISTORY_STORE_TOTAL \(passed); own fixtures retained; no account, personal data or production preferences read")
    }
}
