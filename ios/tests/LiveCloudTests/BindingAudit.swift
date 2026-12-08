import Foundation
import CryptoKit
import Darwin

// Readonly diagnostic. Never resets a binding or prints credential values.
private func readPrivate(_ url: URL, limit: Int = 1024 * 1024) throws -> Data {
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
    guard fd >= 0 else { throw CocoaError(.fileReadNoSuchFile) }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG,
          info.st_mode & 0o077 == 0, info.st_size <= limit else { throw CocoaError(.fileReadNoPermission) }
    return try FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd() ?? Data()
}
private func sections(_ data: Data) throws -> [String: [String: String]] {
    guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
    var result: [String: [String: String]] = [:], current: String?
    for raw in text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}")).split(whereSeparator: \.isNewline) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
        if line.hasPrefix("["), line.hasSuffix("]") {
            let name = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
            guard result[name] == nil else { throw CocoaError(.fileReadCorruptFile) }
            result[name] = [:]; current = name
        } else {
            guard let current, let split = line.firstIndex(of: "=") else { throw CocoaError(.fileReadCorruptFile) }
            let key = String(line[..<split]).trimmingCharacters(in: .whitespaces)
            guard result[current]?[key] == nil else { throw CocoaError(.fileReadCorruptFile) }
            result[current]?[key] = String(line[line.index(after: split)...]).trimmingCharacters(in: .whitespaces)
        }
    }
    return result
}
private func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
@main private struct BindingAudit {
    static func main() throws {
        let defaults = UserDefaults(suiteName: "com.github.niklaus85.OpenCommander")!
        guard let data = defaults.data(forKey: CloudConnection.defaultsKey),
              let profile = try JSONDecoder().decode([CloudConnection].self, from: data).first(where: { $0.kind == "drive" }) else { exit(3) }
        try profile.validate()
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/OpenCommander/CloudPins")
        let key = digest(Data((profile.configPath + "\0" + profile.remote + "\0" + profile.kind).utf8))
        let pin = try JSONSerialization.jsonObject(with: readPrivate(root.appendingPathComponent(key + ".json"), limit: 4096)) as! [String: Any]
        let current = try sections(readPrivate(URL(fileURLWithPath: profile.configPath)))
        let currentDigest = try digest(JSONSerialization.data(withJSONObject: current[profile.remote] ?? [:], options: .sortedKeys))
        print("CURRENT_MATCHES_EXISTING_BINDING \(pin["digest"] as? String == currentDigest)")
        var matches = 0
        for directory in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) where directory.lastPathComponent.hasPrefix("lease-") {
            guard let snapshot = try? sections(readPrivate(directory.appendingPathComponent("rclone.conf"))),
                  let selected = snapshot[profile.remote] else { continue }
            let oldDigest = try digest(JSONSerialization.data(withJSONObject: selected, options: .sortedKeys))
            guard oldDigest == pin["digest"] as? String else { continue }
            matches += 1
            var old = snapshot, new = current
            old[profile.remote]?.removeValue(forKey: "token"); new[profile.remote]?.removeValue(forKey: "token")
            print("BOUND_BEFORE_IMAGE_FOUND immutable_configuration_matches=\(old == new)")
        }
        print("BOUND_BEFORE_IMAGE_COUNT \(matches); no files modified")
    }
}
