import Foundation
import Darwin

/// Only creates/verifies an explicitly owned, empty post-install UI fixture.
/// This helper never drives a UI and never removes or replaces an item.
@main struct InstallSmokeFixture {
    static func main() throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 3, ["prepare", "verify"].contains(arguments[1]),
              let physical = realpath(arguments[2], nil) else { throw CocoaError(.fileReadInvalidFileName) }
        defer { free(physical) }
        let root = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
        let prefix = "OpenCommander-InstallSmoke-"
        guard root.deletingLastPathComponent().path == "/private/tmp",
              root.lastPathComponent.hasPrefix(prefix),
              UUID(uuidString: String(root.lastPathComponent.dropFirst(prefix.count))) != nil else {
            throw CocoaError(.fileReadNoPermission)
        }
        let fm = FileManager.default
        let incoming = Data("Owned Finder to OpenCommander smoke fixture. Grüße 日本語.\n".utf8)
        let outgoing = Data("Owned OpenCommander to Finder smoke fixture. Grüße 日本語.\n".utf8)
        if arguments[1] == "prepare" {
            guard try fm.contentsOfDirectory(atPath: root.path).isEmpty else { throw CocoaError(.fileWriteFileExists) }
            for name in ["Local", "OpenCommander-MacUITest-FinderIncoming", "OpenCommander-MacUITest-FinderOutgoing"] {
                try fm.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: false)
            }
            try incoming.write(to: root.appendingPathComponent("OpenCommander-MacUITest-FinderIncoming/FromFinder.txt"), options: .withoutOverwriting)
            try outgoing.write(to: root.appendingPathComponent("Local/FromOpenCommander.txt"), options: .withoutOverwriting)
            print("PREPARED owned files only; UI transfers have not yet been tested")
        } else {
            for (path, bytes) in [("OpenCommander-MacUITest-FinderIncoming/FromFinder.txt", incoming), ("Local/FromFinder.txt", incoming),
                                  ("Local/FromOpenCommander.txt", outgoing), ("OpenCommander-MacUITest-FinderOutgoing/FromOpenCommander.txt", outgoing)] {
                guard try Data(contentsOf: root.appendingPathComponent(path)) == bytes else { throw CocoaError(.fileReadCorruptFile) }
            }
            print("PASS post-install Finder↔OpenCommander copies: both sources preserved and both destinations byte-exact")
        }
    }
}
