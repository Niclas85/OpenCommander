import Foundation
import CryptoKit
import Darwin

/// Alternate desktop profiles own their durable state and Keychain namespace.
struct CommanderProfile {
    struct Selection {
        let path: String?
        let remainingArguments: [String]
    }

    static func extract(from arguments: [String]) throws -> Selection {
        var remaining: [String] = []
        var path: String?
        var index = arguments.startIndex
        while index < arguments.endIndex {
            let argument = arguments[index]
            index += 1
            if argument == "--" {
                remaining.append(argument)
                remaining.append(contentsOf: arguments[index...])
                break
            }
            if argument == "--left" || argument == "--right" {
                remaining.append(argument)
                if index < arguments.endIndex {
                    remaining.append(arguments[index])
                    index += 1
                }
                continue
            }
            if argument == "--state-dir" || argument.hasPrefix("--state-dir=") {
                guard path == nil else { throw CocoaError(.fileReadInvalidFileName) }
                let value: String
                if argument == "--state-dir" {
                    guard index < arguments.endIndex else { throw CocoaError(.fileReadInvalidFileName) }
                    value = arguments[index]
                    index += 1
                } else {
                    value = String(argument.dropFirst("--state-dir=".count))
                }
                guard !value.isEmpty, !value.hasPrefix("-"), !value.contains("\0") else {
                    throw CocoaError(.fileReadInvalidFileName)
                }
                path = value
            } else {
                remaining.append(argument)
            }
        }
        return Selection(path: path, remainingArguments: remaining)
    }

    let directory: URL
    let namespace: String
    let defaults: UserDefaults

    init(path: String, bundleIdentifier: String, reservedDirectories: [URL]) throws {
        let fm = FileManager.default
        let requested = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
        let location = requested.resolvingSymlinksInPath().standardizedFileURL
        func identity(_ url: URL) -> String {
            let canonical = url.resolvingSymlinksInPath().standardizedFileURL
            let normalized = canonical.path.precomposedStringWithCanonicalMapping
            let volume = try? canonical.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            return volume?.volumeSupportsCaseSensitiveNames == false ? normalized.lowercased() : normalized
        }
        func overlapsReserved(_ url: URL) -> Bool {
            let candidate = identity(url)
            return reservedDirectories.contains {
                let reserved = identity($0)
                return candidate == reserved || candidate.hasPrefix(reserved + "/") ||
                    reserved.hasPrefix(candidate == "/" ? "/" : candidate + "/")
            }
        }
        guard !overlapsReserved(location) else { throw CocoaError(.fileWriteNoPermission) }
        try fm.createDirectory(at: location, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let resolved = realpath(location.path, nil) else { throw CocoaError(.fileReadNoPermission) }
        defer { free(resolved) }
        let directory = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        var info = stat()
        guard !overlapsReserved(directory), lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw CocoaError(.fileWriteNoPermission) }
        let digest = SHA256.hash(data: Data(identity(directory).utf8))
        let namespace = bundleIdentifier + ".Profile." + digest.map { String(format: "%02x", $0) }.joined()
        guard let defaults = UserDefaults(suiteName: namespace) else { throw CocoaError(.fileWriteNoPermission) }
        self.directory = directory
        self.namespace = namespace
        self.defaults = defaults
    }

#if targetEnvironment(macCatalyst) || os(macOS)
    static let selection = Result { try extract(from: Array(ProcessInfo.processInfo.arguments.dropFirst())) }
    static let current = Result<CommanderProfile?, Error> {
        guard let path = try selection.get().path else { return nil }
        let fm = FileManager.default
        guard let homePath = getpwuid(getuid())?.pointee.pw_dir else { throw CocoaError(.fileReadNoPermission) }
        let homeState = URL(fileURLWithPath: String(cString: homePath), isDirectory: true)
            .appendingPathComponent("Library/Application Support/OpenCommander")
        let containerState = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .map { $0.appendingPathComponent("OpenCommander") }
        return try CommanderProfile(path: path, bundleIdentifier: Bundle.main.bundleIdentifier ?? "OpenCommander",
                                    reservedDirectories: [homeState] + containerState)
    }
    static var alternate: CommanderProfile? { (try? current.get()) ?? nil }
#else
    static var alternate: CommanderProfile? { nil }
#endif
}

extension UserDefaults {
    static var commander: UserDefaults { CommanderProfile.alternate?.defaults ?? .standard }
}

/// Centralized debug/UI-test runtime hooks. In Release builds every gate
/// folds away to `false` / `nil` so production paths cannot diverge.
enum CommanderRuntimeHooks {
    static let macUITestBundleIdentifier = "com.github.niklaus85.OpenCommander.MacUITests"

    static var isMacUITestHost: Bool {
#if DEBUG
        return Bundle.main.bundleIdentifier == macUITestBundleIdentifier
#else
        return false
#endif
    }

    static func hasMacUITestArgument(_ argument: String) -> Bool {
#if DEBUG
        return isMacUITestHost && ProcessInfo.processInfo.arguments.contains(argument)
#else
        return false
#endif
    }

    /// Resolves the isolated temporary QA fixture root when launched under the
    /// Mac UI test bundle. Returns nil in Release builds or outside /private/tmp.
    static func resolveMacUITestRoot(requirePanes: Bool = false) -> URL? {
#if DEBUG
        guard isMacUITestHost else { return nil }
        let resourcePath = Bundle.main.url(forResource: "MacUITestRoot", withExtension: "txt").flatMap { resource -> String? in
            guard let data = try? Data(contentsOf: resource), data.count <= 8192 else { return nil }
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let raw = ProcessInfo.processInfo.environment["OPENCOMMANDER_MAC_UI_ROOT"] ?? resourcePath else { return nil }
        return validateMacUITestRoot(raw, requirePanes: requirePanes)
#else
        return nil
#endif
    }

#if DEBUG
    static var isFolderOnboardingFixture: Bool {
        guard hasMacUITestArgument("--mac-parity-folder-onboarding-with-help"),
              let root = resolveMacUITestRoot(requirePanes: true),
              CommanderProfile.alternate?.directory.path == root.appendingPathComponent("State").path
        else { return false }
        return (try? String(contentsOf: root.appendingPathComponent("Owned.scope"), encoding: .utf8))
            == "Own folder onboarding fixture"
    }

    static func validateMacUITestRoot(_ raw: String, requirePanes: Bool) -> URL? {
        guard raw.utf8.count <= 8192, let physical = realpath(raw, nil) else { return nil }
        defer { free(physical) }
        let root = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
        let prefix = "OpenCommander-MacUITest-"
        let name = root.lastPathComponent
        var info = stat()
        guard root.deletingLastPathComponent().path == "/private/tmp", name.hasPrefix(prefix),
              UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
              lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid() else { return nil }
        if requirePanes {
            for name in ["Left", "Right"] {
                guard lstat(root.appendingPathComponent(name).path, &info) == 0,
                      info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else { return nil }
            }
        }
        return root
    }
#endif
}
