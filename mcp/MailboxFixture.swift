import Foundation

@main struct Fixture {
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let box = MCPMailbox(root: root)
        var files: [String: Data] = [:]
        for write in [true, false] {
            let grant = MCPMailbox.Location(id: UUID().uuidString, name: write ? "Online" : "ReadOnly", provider: "fixture", write: write)
            try box.add(grant) { r in
                switch r.op {
                case "list":
                    return MCPMailbox.Reply(items: files.map { .init(name: $0.key, type: "file", size: Int64($0.value.count), modified: nil) })
                case "read":
                    guard let bytes = files[r.path] else { throw MCPMailbox.Problem.denied }
                    return MCPMailbox.Reply(data: bytes)
                case "create":
                    guard let bytes = r.data, files[r.path] == nil else { throw MCPMailbox.Problem.denied }
                    files[r.path] = bytes
                    return MCPMailbox.Reply()
                default: throw MCPMailbox.Problem.denied
                }
            }
        }
        var st = stat()
        let local = root.resolvingSymlinksInPath().appendingPathComponent("Local").path
        try FileManager.default.createDirectory(atPath: local, withIntermediateDirectories: false)
        guard lstat(local, &st) == 0 else { throw MCPMailbox.Problem.denied }
        try box.add(.init(id: UUID().uuidString, name: "Mac", provider: "filesystem", write: true,
                          folder: local, device: String(st.st_dev), inode: String(st.st_ino), move: true)) { _ in throw MCPMailbox.Problem.denied }
        print("ready"); fflush(stdout)
        while !FileManager.default.fileExists(atPath: root.appendingPathComponent("stop").path) {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        box.stop()
    }
}
