import Foundation

enum DirectoryReadDeadline: Error {
    case elapsed

    @MainActor static func read<Value: Sendable>(
        within remaining: TimeInterval, _ load: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        guard remaining.isFinite, remaining > 0 else { throw Self.elapsed }
        return try await read(until: ContinuousClock.now.advanced(by: .seconds(remaining)), load)
    }

    @MainActor static func read<Value: Sendable>(
        until deadline: ContinuousClock.Instant, _ load: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let clock = ContinuousClock()
        guard clock.now < deadline else { throw Self.elapsed }
        // Cancellation need not make a provider reply immediately. Resume
        // the caller at the deadline and discard a late result.
        let stream = AsyncThrowingStream<Value, Error>(bufferingPolicy: .bufferingOldest(1)) { result in
            let worker = Task { @MainActor in
                do {
                    try Task.checkCancellation()
                    let value = try await load()
                    try Task.checkCancellation()
                    guard clock.now < deadline else { throw Self.elapsed }
                    result.yield(value)
                    result.finish()
                } catch { result.finish(throwing: error) }
            }
            let timeout = Task {
                do { try await clock.sleep(until: deadline) } catch { return }
                result.finish(throwing: Self.elapsed)
            }
            result.onTermination = { _ in worker.cancel(); timeout.cancel() }
        }
        var iterator = stream.makeAsyncIterator()
        guard let value = try await iterator.next() else { throw CancellationError() }
        try Task.checkCancellation()
        return value
    }
}

struct DirectoryListingRetry {
    private var attempts = 0

    mutating func nextDelay(providerDelay: TimeInterval) -> TimeInterval? {
        guard attempts < 3, providerDelay.isFinite, providerDelay >= 0,
              providerDelay <= 86_400 else { return nil }
        attempts += 1
        return max(TimeInterval(attempts * 10), providerDelay)
    }
}

/// Display-only requests can share I/O. Cancellation belongs to each waiter;
/// cancelling one pane never cancels another pane's pending directory read.
@MainActor final class SharedDirectoryReads<Value> {
    private final class Entry {
        var waiters: [UUID: CheckedContinuation<Result<Value, Error>, Never>] = [:]
        var task: Task<Void, Never>?
    }
    private var entries: [String: Entry] = [:]

    func value(for requestedKey: String, joining alternateKey: String? = nil,
               load: @escaping @MainActor () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        // An alias may have been verified after its request started. Prefer
        // the canonical key for new work, but finish any pending alias read.
        let key: String
        if let alternateKey, entries[requestedKey] == nil, entries[alternateKey] != nil {
            key = alternateKey
        } else {
            key = requestedKey
        }
        let waiter = UUID()
        let result: Result<Value, Error> = await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: .failure(CancellationError()))
                    return
                }
                if let entry = entries[key] { entry.waiters[waiter] = continuation; return }
                let entry = Entry(); entry.waiters[waiter] = continuation; entries[key] = entry
                entry.task = Task { [weak self, weak entry] in
                    let result: Result<Value, Error>
                    do { result = .success(try await load()) } catch { result = .failure(error) }
                    guard let self, let entry, self.entries[key] === entry else { return }
                    self.entries.removeValue(forKey: key)
                    let waiters = entry.waiters; entry.waiters.removeAll()
                    for continuation in waiters.values { continuation.resume(returning: result) }
                }
            }
        }, onCancel: {
            Task { @MainActor [weak self] in self?.cancel(waiter, key: key) }
        })
        // The loader may resume this waiter before the cancellation handler's
        // actor turn. A cancelled pane must discard both lists and failures.
        try Task.checkCancellation()
        return try result.get()
    }
    private func cancel(_ waiter: UUID, key: String) {
        guard let entry = entries[key], let continuation = entry.waiters.removeValue(forKey: waiter) else { return }
        continuation.resume(returning: .failure(CancellationError()))
        if entry.waiters.isEmpty { entries.removeValue(forKey: key); entry.task?.cancel() }
    }
    func invalidate(except preservedKey: String? = nil) {
        let preserved = preservedKey.flatMap { entries.removeValue(forKey: $0) }
        let previous = entries; entries.removeAll()
        if let preservedKey, let preserved { entries[preservedKey] = preserved }
        for entry in previous.values {
            entry.task?.cancel()
            let waiters = entry.waiters; entry.waiters.removeAll()
            for continuation in waiters.values { continuation.resume(returning: .failure(CancellationError())) }
        }
    }
}
