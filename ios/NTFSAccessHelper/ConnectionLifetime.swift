import Foundation

// Called on the serial queue that owns device leases. A connection remains
// registered until its worker has closed and restored device permissions.
final class NTFSAccessConnectionLifetime {
    private let queue: DispatchQueue
    private let idleDelay: DispatchTimeInterval
    private let onIdle: () -> Void
    private var connections = Set<UUID>()
    private var idleExit: DispatchWorkItem?

    init(queue: DispatchQueue, idleDelay: DispatchTimeInterval = .seconds(15), onIdle: @escaping () -> Void) {
        self.queue = queue
        self.idleDelay = idleDelay
        self.onIdle = onIdle
    }

    func connected(_ id: UUID) {
        idleExit?.cancel()
        idleExit = nil
        connections.insert(id)
    }

    func disconnected(_ id: UUID) {
        guard connections.remove(id) != nil else { return }
        scheduleIdleExit()
    }

    func scheduleIdleExit() {
        guard connections.isEmpty, idleExit == nil else { return }
        let exitWhenIdle = DispatchWorkItem { [weak self] in
            guard let self, self.connections.isEmpty else { return }
            self.idleExit = nil
            self.onIdle()
        }
        idleExit = exitWhenIdle
        queue.asyncAfter(deadline: .now() + idleDelay, execute: exitWhenIdle)
    }
}
