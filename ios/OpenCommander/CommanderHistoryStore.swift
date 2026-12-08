#if os(macOS) || targetEnvironment(macCatalyst)
import Foundation
import CryptoKit

/// A test host without its temporary fixture must never migrate its empty
/// preferences into the production app's durable history/queue directories.
enum CommanderDesktopDataDirectory {
    static func root(home: URL, bundleIdentifier: String?, fixture: URL?) -> URL {
        let production = home.appendingPathComponent("Library/Application Support/OpenCommander", isDirectory: true)
        if bundleIdentifier == "com.github.niklaus85.OpenCommander.MacUITests" {
            return fixture ?? production.appendingPathComponent("MacUITests", isDirectory: true)
        }
        return production
    }
}

/// One fsynced envelope owns both visible history and transfer completion IDs.
/// Immutable encoded state prevents an Undo's mutable FileUndoRecord references
/// from modifying the committed baseline before publication succeeds.
@MainActor final class CommanderHistoryStore {
    struct Snapshot {
        let history: [OperationType]
        let transferIDs: Set<UUID>
    }
    private struct CloudCommit: Codable { let id: UUID; let proof: Data }
    private struct Envelope: Codable {
        var version = 1
        var history: [OperationType]
        var transferIDs: Set<UUID>
        var cloud: [CloudCommit]
        var local: [CloudCommit]?
    }
    enum Failure: Error { case invalid, unavailable, conflictingReceipt }
    private let store: CommanderPrivateStore
    private var encoded: Data
    private(set) var unavailable = false
    private static let maximum = 128 * 1024 * 1024
    private static let filename = "history-v1.json"
    /// A malformed newer envelope must not silently fall back to an older,
    /// potentially incomplete history. This is evaluated only on first import.
    static func legacySnapshot(v2: Data?, v1: Data?) throws -> Snapshot {
        struct Legacy: Decodable { let history: [OperationType]; let transferIDs: Set<UUID> }
        if let data = v2 {
            guard data.count <= maximum else { throw Failure.invalid }
            let value = try JSONDecoder().decode(Legacy.self, from: data)
            return Snapshot(history: value.history, transferIDs: value.transferIDs)
        }
        if let data = v1 {
            guard data.count <= maximum else { throw Failure.invalid }
            return Snapshot(history: try JSONDecoder().decode([OperationType].self, from: data), transferIDs: [])
        }
        return Snapshot(history: [], transferIDs: [])
    }
    init(directory: URL, migration: Snapshot = Snapshot(history: [], transferIDs: []),
         migrationLoader: (() throws -> Snapshot)? = nil,
         checkpoint: ((String) throws -> Void)? = nil) throws {
        store = try CommanderPrivateStore(directory, checkpoint: checkpoint)
        if let data = try store.read(Self.filename, maximum: Self.maximum) {
            _ = try Self.decode(data); encoded = data
        } else {
            let initial = try migrationLoader?() ?? migration
            let value = Envelope(history: initial.history, transferIDs: initial.transferIDs, cloud: [])
            let data = try Self.encode(value)
            try store.write(data, name: Self.filename, maximum: Self.maximum)
            encoded = data
        }
    }
    func snapshot() throws -> Snapshot {
        let value = try Self.decode(encoded)
        return Snapshot(history: value.history, transferIDs: value.transferIDs)
    }
    func hasCloudCommit(_ id: UUID) throws -> Bool {
        guard !unavailable else { throw Failure.unavailable }
        return try Self.decode(encoded).cloud.contains { $0.id == id }
    }
    func replace(history: [OperationType], transferIDs: Set<UUID>) throws {
        guard !unavailable else { throw Failure.unavailable }
        var value = try Self.decode(encoded)
        value.history = history; value.transferIDs = transferIDs
        try publish(value)
    }
    /// A successful prior commit is retained after Undo/removal of its visible
    /// row. Retrying that receipt can never resurrect the row or repeat Undo.
    func acceptCloud(id: UUID, operations: [OperationType]) throws -> Snapshot {
        guard !unavailable else { throw Failure.unavailable }
        guard !operations.isEmpty, operations.count <= 1000 else { throw Failure.invalid }
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let data = try autoreleasepool { try encoder.encode(operations) }
        guard data.count <= 32 * 1024 * 1024 else { throw Failure.invalid }
        let proof = Data(SHA256.hash(data: data))
        var value = try Self.decode(encoded)
        if let previous = value.cloud.first(where: { $0.id == id }) {
            guard previous.proof == proof else { throw Failure.conflictingReceipt }
            return Snapshot(history: value.history, transferIDs: value.transferIDs)
        }
        value.history += operations
        value.cloud.append(CloudCommit(id: id, proof: proof))
        try publish(value)
        return try snapshot()
    }
    func acceptLocal(id: UUID, operation: OperationType) throws -> Snapshot {
        guard !unavailable else { throw Failure.unavailable }
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(operation)
        guard data.count <= 1024 * 1024 else { throw Failure.invalid }
        let proof = Data(SHA256.hash(data: data))
        var value = try Self.decode(encoded)
        if let previous = value.local?.first(where: { $0.id == id }) {
            guard previous.proof == proof else { throw Failure.conflictingReceipt }
            return try snapshot()
        }
        // Old acknowledged IDs lack a receipt proof. Do not resurrect an old
        // visible row after Undo when importing those compatibility envelopes.
        if value.transferIDs.contains(id) { return try snapshot() }
        if case .delete(let incoming) = operation,
           let batchID = incoming.first?.deletionBatchID {
            let origin = incoming.first?.deletionToSystemTrash
            guard origin != nil, incoming.allSatisfy({ $0.deletionBatchID == batchID && $0.deletionToSystemTrash == origin }),
                  Set(incoming.map(\.source)).count == incoming.count,
                  Set(incoming.map(\.destination)).count == incoming.count else { throw Failure.invalid }
            let matches = value.history.indices.filter { index in
                guard case .delete(let records) = value.history[index] else { return false }
                return records.contains { $0.deletionBatchID == batchID }
            }
            guard matches.count <= 1 else { throw Failure.invalid }
            if let index = matches.first, case .delete(let existing) = value.history[index] {
                guard existing.allSatisfy({ $0.deletionBatchID == batchID && $0.deletionToSystemTrash == origin }),
                      Set(existing.map(\.source)).isDisjoint(with: incoming.map(\.source)),
                      Set(existing.map(\.destination)).isDisjoint(with: incoming.map(\.destination)) else { throw Failure.conflictingReceipt }
                // Each job retains its immutable acknowledgement proof; only the
                // visible recovery action is grouped. Publish both atomically.
                value.history[index] = .delete(files: existing + incoming)
            } else { value.history.append(operation) }
        } else {
            if case .delete(let records) = operation,
               records.contains(where: { $0.deletionBatchID != nil }) { throw Failure.invalid }
            value.history.append(operation)
        }
        value.transferIDs.insert(id)
        value.local = (value.local ?? []) + [CloudCommit(id: id, proof: proof)]
        try publish(value); return try snapshot()
    }
    private func publish(_ value: Envelope) throws {
        let next = try Self.encode(value)
        do {
            try store.write(next, name: Self.filename, maximum: Self.maximum)
            encoded = next
        } catch {
            // rename may already have published the new envelope when directory
            // fsync or its acknowledgement fails. Reload before permitting a
            // retry, otherwise that retry could append a second identical row.
            do {
                guard let data = try store.read(Self.filename, maximum: Self.maximum) else { throw Failure.unavailable }
                _ = try Self.decode(data); encoded = data
            } catch { unavailable = true }
            throw error
        }
    }
    private static func decode(_ data: Data) throws -> Envelope {
        guard data.count <= maximum else { throw Failure.invalid }
        let value = try autoreleasepool { try JSONDecoder().decode(Envelope.self, from: data) }
        try validate(value); return value
    }
    private static func encode(_ value: Envelope) throws -> Data {
        try validate(value)
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let data = try autoreleasepool { try encoder.encode(value) }
        guard data.count <= maximum else { throw Failure.invalid }; return data
    }
    private static func validate(_ value: Envelope) throws {
        guard value.version == 1, value.history.count <= 100_000, value.transferIDs.count <= 100_000,
              value.cloud.count <= 100_000, Set(value.cloud.map(\.id)).count == value.cloud.count,
              (value.local?.count ?? 0) <= 100_000,
              Set((value.local ?? []).map(\.id)).count == (value.local?.count ?? 0),
              (value.local ?? []).allSatisfy({ $0.proof.count == 32 && value.transferIDs.contains($0.id) }),
              value.cloud.allSatisfy({ $0.proof.count == 32 }) else { throw Failure.invalid }
    }
}
#endif
