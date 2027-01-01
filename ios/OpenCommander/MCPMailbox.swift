#if targetEnvironment(macCatalyst) || os(macOS)
import Foundation
import Darwin

/// Per-launch, owner-only mailbox. Never persist cloud credentials or account IDs.
@MainActor final class MCPMailbox {
    struct Request: Decodable {
        let id, op, path: String
        let data: Data?
        let expires: Double
    }
    struct Item: Encodable {
        let name, type: String
        let size: Int64?
        let modified: String?
    }
    struct Reply: Encodable {
        var ok = true
        var data: Data?
        var items: [Item]?
    }
    struct Location: Encodable {
        let id, name, provider: String
        let write: Bool
        var folder: String? = nil
        var device: String? = nil
        var inode: String? = nil
        var move = false
    }
    private struct Active: Encodable {
        let session: String
        let locations: [Location]
    }
    enum Problem: Error { case denied }
    typealias Handler = @MainActor (Request) async throws -> Reply
    private var handlers: [String: Handler] = [:]
    private(set) var locations = [Location]()
    private let root: URL
    private let session = UUID().uuidString
    private var directory: URL { root.appendingPathComponent(session) }
    private var active: URL { root.appendingPathComponent("active.json") }
    private var worker: Task<Void, Never>?
    private var pendingURL: URL?
    private var heartbeat: Timer?
    private let fm = FileManager.default
    init(root: URL) { self.root = root }

    func add(_ location: Location, handler: @escaping Handler) throws {
        for url in [root, directory] {
            if !fm.fileExists(atPath: url.path) {
                try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            var st = stat()
            guard lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR,
                  st.st_uid == geteuid(), st.st_mode & 0o077 == 0 else { throw Problem.denied }
        }
        handlers[location.id] = handler
        locations.append(location)
        do { try publish() } catch { revoke(location.id); throw error }
        if heartbeat == nil {
            heartbeat = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                Task { @MainActor in try? self?.publish() }
            }
        }
        if worker == nil {
            worker = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.process()
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
            }
        }
    }
    private func publish() throws {
        guard !locations.isEmpty else { return }
        try JSONEncoder().encode(Active(session: session, locations: locations)).write(to: active, options: .atomic)
    }
    func revoke(_ id: String) {
        handlers.removeValue(forKey: id)
        locations.removeAll { $0.id == id }
        if locations.isEmpty { stop() } else { try? publish() }
    }
    func stop() {
        guard worker != nil || heartbeat != nil else { return }
        worker?.cancel(); worker = nil
        heartbeat?.invalidate(); heartbeat = nil
        handlers.removeAll(); locations.removeAll()
        try? fm.removeItem(at: active)
        try? fm.removeItem(at: directory)
    }
    func allowed(_ r: Request) -> Bool {
        let now = Date().timeIntervalSince1970 * 1000
        return (pendingURL.map { fm.fileExists(atPath: $0.path) } ?? true) && handlers[r.id] != nil && !Task.isCancelled && now < r.expires && r.expires <= now + 121000
    }
    private func process() async {
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path),
              let file = names.first(where: { $0.hasSuffix(".req") && UUID(uuidString: String($0.dropLast(4))) != nil }) else { return }
        let url = directory.appendingPathComponent(file)
        let reply = url.deletingPathExtension().appendingPathExtension("res")
        var st = stat()
        guard lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == geteuid(),
              st.st_nlink == 1, st.st_mode & 0o077 == 0, st.st_size <= 12 * 1024 * 1024,
              let request = try? JSONDecoder().decode(Request.self, from: Data(contentsOf: url)),
              allowed(request), let handler = handlers[request.id] else {
            try? fm.removeItem(at: url)
            try? JSONEncoder().encode(Reply(ok: false)).write(to: reply, options: .atomic)
            return
        }
        pendingURL = url
        defer { pendingURL = nil }
        let result: Reply
        do {
            let components = request.path.split(separator: "/", omittingEmptySubsequences: false)
            guard request.path.utf8.count <= 4096,
                  (request.path.isEmpty && request.op == "list") || (!request.path.isEmpty && components.allSatisfy({
                      !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\\") && !$0.contains(":") && !$0.contains("\0")
                  })),
                  ["list","read","create","mkdir"].contains(request.op),
                  ["list","read"].contains(request.op) || locations.contains(where: { $0.id == request.id && $0.write })
            else { throw Problem.denied }
            result = try await handler(request)
        } catch { result = Reply(ok: false) }
        guard allowed(request), fm.fileExists(atPath: url.path) else { try? fm.removeItem(at: url); return }
        try? JSONEncoder().encode(result).write(to: reply, options: .atomic)
        try? fm.removeItem(at: url)
    }
}
#endif
