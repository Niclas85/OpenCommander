import Foundation
import Darwin

@MainActor enum LocalMoveAccessQA {
    private final class ReadGate: @unchecked Sendable {
        private let condition = NSCondition()
        private var arrived = false, released = false
        var entered: Bool { condition.lock(); defer { condition.unlock() }; return arrived }
        func hold(_ bytes: Int64) {
            guard bytes > 0 else { return }
            condition.lock(); defer { condition.unlock() }
            guard !arrived else { return }; arrived = true
            while !released { condition.wait() }
        }
        func release() { condition.lock(); released = true; condition.broadcast(); condition.unlock() }
    }
    private struct Failure: Error { let message: String }
    private static func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !value() { throw Failure(message: message) }
    }
    private static func refuses(_ body: () throws -> Void) throws {
        do { try body() } catch { return }; throw Failure(message: "Unexpected local access authorization")
    }
    static func child(_ argument: String) throws {
        guard argument.hasPrefix("/private/tmp/OpenCommander-LocalAccess-"), let canonical = realpath(argument, nil) else { throw Failure(message: "Invalid own child fixture") }
        defer { free(canonical) }
        guard String(cString: canonical) == argument else { throw Failure(message: "Retargeted child fixture") }
        let root = URL(fileURLWithPath: argument, isDirectory: true)
        let cap = try JSONDecoder().decode(CommanderLocalMoveAccess.self, from: Data(contentsOf: root.appendingPathComponent("access.json")))
        let original = root.appendingPathComponent("Roundtrip/Proof.txt")
        let scope = try cap.open(for: original); defer { scope.close() }
        try check(try Data(contentsOf: original) == Data("persisted parent access".utf8), "Child read wrong own source")
        let mode = cap.token.bookmark == nil ? "existing-path-permissions" : cap.token.scoped ? "security-scoped-bookmark" : "ordinary-bookmark"
        print("PASS actual fresh-process local access/identity reopen; mode=\(mode); own source only")
    }
    static func run() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-LocalAccess-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        print("LOCAL_ACCESS_FIXTURE \(root.path)")
        func source(_ directory: String, _ text: String = "source preserved") throws -> URL {
            let parent = root.appendingPathComponent(directory, isDirectory: true)
            try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = parent.appendingPathComponent("Proof.txt")
            try Data(text.utf8).write(to: file); return file
        }
        do {
            let original = try source("Lifetime"), parent = original.deletingLastPathComponent()
            var starts = 0, stops = 0
            let transport = CommanderLocalMoveAccess.Transport(create: { _ in .init(bookmark: Data("OWNED_FAKE_SCOPE".utf8), scoped: true) }, resolve: { _ in parent }, start: { _ in starts += 1; return true }, stop: { _ in stops += 1 })
            let cap = try CommanderLocalMoveAccess.capture(original, transport: transport)
            let decoded = try JSONDecoder().decode(CommanderLocalMoveAccess.self, from: JSONEncoder().encode(cap))
            try check(decoded == cap, "Access identity did not persist")
            let lease = try decoded.open(for: original, transport: transport)
            await Task.yield()
            try check(starts == 1 && stops == 0, "Grant released while asynchronous worker still owns it")
            lease.close(); lease.close()
            try check(stops == 1, "Grant not released exactly once")
            print("PASS local access grant persists parent identity and lives across async suspension; explicit close/deinit are idempotent")
        }
        do {
            let original = try source("Substitution"), other = try source("Unrelated")
            var stops = 0
            let transport = CommanderLocalMoveAccess.Transport(create: { _ in .init(bookmark: Data([1]), scoped: true) }, resolve: { _ in other.deletingLastPathComponent() }, start: { _ in true }, stop: { _ in stops += 1 })
            let cap = try CommanderLocalMoveAccess.capture(original, transport: transport)
            try refuses { _ = try cap.open(for: original, transport: transport) }
            try check(stops == 1 && Data(contentsOf: original) == Data("source preserved".utf8), "Substituted grant leaked or source changed")
            var revoked = transport
            revoked.resolve = { _ in throw CocoaError(.fileReadNoPermission) }
            do { _ = try cap.open(for: original, transport: revoked); throw Failure(message: "Revoked grant accepted") }
            catch let error as NSError {
                try check(error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoPermissionError, "Access failure lost permission error")
                let language = L10n.currentLanguage; L10n.currentLanguage = "de"; defer { L10n.currentLanguage = language }
                try check(HistoryFailure.presentation(error) == L10n.get("history_error_permission"), "Access refusal not localized for German History")
            }
            print("PASS substituted/revoked bookmark resolution refuses, closes temporary grant and reports localized permission failure; source remains intact")
        }
        do {
            let original = try source("ReplacedParent"), parent = original.deletingLastPathComponent()
            let transport = CommanderLocalMoveAccess.Transport(create: { _ in .init(bookmark: nil, scoped: false) }, resolve: { _ in parent })
            let cap = try CommanderLocalMoveAccess.capture(original, transport: transport), snapshot = try SafeFileOperations.snapshot(original)
            let retained = root.appendingPathComponent("OriginalParent")
            try fm.moveItem(at: parent, to: retained)
            try fm.createDirectory(at: parent, withIntermediateDirectories: false)
            try fm.linkItem(at: retained.appendingPathComponent(original.lastPathComponent), to: original)
            try check(try SafeFileOperations.snapshot(original) == snapshot, "Hardlink fixture did not retain the old file fingerprint")
            try refuses { _ = try cap.open(for: original, transport: transport) }
            try check(fm.fileExists(atPath: original.path) && fm.fileExists(atPath: retained.appendingPathComponent(original.lastPathComponent).path), "Parent replacement touched a source link")
            print("PASS replaced parent refuses even with identical source inode/content fingerprint via hardlink; both source links remain")
        }
        do {
            let a = try source("AliasA"), b = try source("AliasB")
            let alias = root.appendingPathComponent("SourceAlias")
            try fm.createSymbolicLink(at: alias, withDestinationURL: a.deletingLastPathComponent())
            let original = alias.appendingPathComponent("Proof.txt")
            let transport = CommanderLocalMoveAccess.Transport(create: { _ in .init(bookmark: Data([1]), scoped: true) }, resolve: { _ in a.deletingLastPathComponent() }, start: { _ in true }, stop: { _ in })
            let cap = try CommanderLocalMoveAccess.capture(original, transport: transport)
            try fm.removeItem(at: alias); try fm.createSymbolicLink(at: alias, withDestinationURL: b.deletingLastPathComponent())
            try refuses { _ = try cap.open(for: original, transport: transport) }
            try check(try Data(contentsOf: a) == Data("source preserved".utf8) && Data(contentsOf: b) == Data("source preserved".utf8), "Alias retarget touched either source")
            print("PASS source-parent symlink retarget cannot redirect persisted grant to another source directory")
        }
        do {
            let original = try source("CreationRace"), parent = original.deletingLastPathComponent()
            let transport = CommanderLocalMoveAccess.Transport(create: { _ in
                try fm.moveItem(at: parent, to: root.appendingPathComponent("CreationRaceOld"))
                try fm.createDirectory(at: parent, withIntermediateDirectories: false)
                return .init(bookmark: nil, scoped: false)
            }, resolve: { _ in parent })
            try refuses { _ = try CommanderLocalMoveAccess.capture(original, transport: transport) }
            let malformed = CommanderLocalMoveAccess(parent: parent.path, physical: parent.path, device: 1, inode: 1, token: .init(bookmark: nil, scoped: true))
            try refuses { try malformed.validate(for: original) }
            print("PASS parent replacement during capture and security-scoped token without bookmark refuse before journal publication")
        }
        do {
            let original = try source("Prüfung_日本")
            let cap = try CommanderLocalMoveAccess.capture(original)
            let decoded = try JSONDecoder().decode(CommanderLocalMoveAccess.self, from: JSONEncoder().encode(cap))
            let lease = try decoded.open(for: original); defer { lease.close() }
            try check(try Data(contentsOf: original) == Data("source preserved".utf8), "Unicode parent access changed source")
            print("PASS actual Unicode parent bookmark survives Codable and reopens the same source identity")
        }
        do {
            let original = try source("Cancellation")
            try Data(repeating: 0x5a, count: 2 * 1024 * 1024).write(to: original)
            let parent = original.deletingLastPathComponent(), gate = ReadGate()
            var stops = 0
            let transport = CommanderLocalMoveAccess.Transport(create: { _ in .init(bookmark: Data([1]), scoped: true) }, resolve: { _ in parent }, start: { _ in true }, stop: { _ in stops += 1 })
            let cap = try CommanderLocalMoveAccess.capture(original, transport: transport)
            let task = Task { @MainActor in
                let lease = try cap.open(for: original, transport: transport); defer { lease.close() }
                return try await CommanderLocalMoveAccess.fingerprint(original, progress: { gate.hold($0) })
            }
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while !gate.entered && ProcessInfo.processInfo.systemUptime < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
            guard gate.entered else { gate.release(); task.cancel(); throw Failure(message: "Actual verification reader did not start") }
            task.cancel()
            try check(stops == 0, "Requested cancellation released grant before actual IO stopped")
            gate.release()
            do { _ = try await task.value; throw Failure(message: "Cancelled reader declared a fingerprint") }
            catch is CancellationError { }
            try check(stops == 1 && Data(contentsOf: original) == Data(repeating: 0x5a, count: 2 * 1024 * 1024), "Cancelled verification leaked scope or modified original")
            print("PASS actual streaming fingerprint cancellation stops worker without declaring success; grant stays until IO returns and closes once")
        }
        do {
            let original = try source("Retain"), cap = try CommanderLocalMoveAccess.capture(original)
            let recovery = original.deletingLastPathComponent().appendingPathComponent("Recovery.txt")
            let fingerprint = try await CommanderLocalMoveAccess.fingerprint(original)
            try await CommanderLocalMoveAccess.retain(original, at: recovery, fingerprint: fingerprint, parentDevice: cap.device, parentInode: cap.inode)
            try check(!fm.fileExists(atPath: original.path) && Data(contentsOf: recovery) == Data("source preserved".utf8), "Atomic retention lost source")
            try Data("new original".utf8).write(to: original)
            do {
                try await CommanderLocalMoveAccess.retain(original, at: recovery, fingerprint: try await CommanderLocalMoveAccess.fingerprint(original), parentDevice: cap.device, parentInode: cap.inode)
                throw Failure(message: "Existing recovery overwritten")
            } catch is Failure { throw Failure(message: "Existing recovery overwritten") } catch { }
            try check(try Data(contentsOf: original) == Data("new original".utf8) && Data(contentsOf: recovery) == Data("source preserved".utf8), "Retention collision changed a file")
            print("PASS atomic source retention and existing recovery collision preserve exact bytes without replacement")
        }
        do {
            let original = try source("RetainChanged"), cap = try CommanderLocalMoveAccess.capture(original)
            let recovery = original.deletingLastPathComponent().appendingPathComponent("Recovery.txt")
            let fingerprint = try await CommanderLocalMoveAccess.fingerprint(original)
            do {
                try await CommanderLocalMoveAccess.retain(original, at: recovery, fingerprint: fingerprint, parentDevice: cap.device, parentInode: cap.inode, checkpoint: {
                    try Data("changed at rename boundary".utf8).write(to: original)
                })
                throw Failure(message: "Changed source declared retained")
            } catch is Failure { throw Failure(message: "Changed source declared retained") } catch { }
            try check(try Data(contentsOf: original) == Data("changed at rename boundary".utf8) && !fm.fileExists(atPath: recovery.path), "Rollback lost changed source")
            print("PASS source edit at rename boundary is detected and rolled back with changed bytes preserved")
        }
        do {
            let a = try source("RetainAliasA", "A source"), b = try source("RetainAliasB", "B source")
            let alias = root.appendingPathComponent("RetainAlias")
            try fm.createSymbolicLink(at: alias, withDestinationURL: a.deletingLastPathComponent())
            let original = alias.appendingPathComponent("Proof.txt"), cap = try CommanderLocalMoveAccess.capture(original)
            let recovery = URL(fileURLWithPath: cap.physical).appendingPathComponent("Recovery.txt")
            let fingerprint = try await CommanderLocalMoveAccess.fingerprint(original)
            do {
                try await CommanderLocalMoveAccess.retain(original, at: recovery, fingerprint: fingerprint, parentDevice: cap.device, parentInode: cap.inode, checkpoint: {
                    try FileManager.default.removeItem(at: alias)
                    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: b.deletingLastPathComponent())
                })
                throw Failure(message: "Retargeted source declared retained")
            } catch is Failure { throw Failure(message: "Retargeted source declared retained") } catch { }
            try check(try Data(contentsOf: a) == Data("A source".utf8) && Data(contentsOf: b) == Data("B source".utf8) && !fm.fileExists(atPath: recovery.path), "Retarget rollback changed either source")
            print("PASS parent alias retarget at rename boundary refuses; held directory rollback preserves both sources")
        }
        do {
            let original = try source("Roundtrip", "persisted parent access")
            let cap = try CommanderLocalMoveAccess.capture(original)
            try CommanderPrivateStore(root).write(try JSONEncoder().encode(cap), name: "access.json", maximum: 2 * 1024 * 1024)
            let child = Process(), output = Pipe()
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); child.arguments = ["--access-child", root.path]
            child.standardInput = FileHandle.nullDevice; child.standardOutput = output; child.standardError = output
            try child.run()
            let deadline = ProcessInfo.processInfo.systemUptime + 15
            while child.isRunning, ProcessInfo.processInfo.systemUptime < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
            if child.isRunning { child.terminate(); throw Failure(message: "Bookmark child did not finish") }
            let result = output.fileHandleForReading.readDataToEndOfFile()
            try check(child.terminationStatus == 0, "Actual fresh-process bookmark check failed: " + String(decoding: result, as: UTF8.self))
            print(String(decoding: result, as: UTF8.self), terminator: "")
        }
        print("PASS LOCAL_MOVE_ACCESS_TOTAL 11; own local fixtures; no real account, new permission or remote mutation")
    }
}
