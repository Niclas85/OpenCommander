import UIKit

/// Encapsulates platform-specific capabilities and OS integrations so UI
/// controllers can avoid scattering raw `#if targetEnvironment(macCatalyst)` checks.
@MainActor protocol CommanderPlatformAdapter {
    var supportsFolderTabs: Bool { get }
    var supportsDirectFilesystemAccess: Bool { get }
    func formatWindowTitle(profileName: String?, location: String?) -> String
    func applyWindowTitle(_ title: String, in view: UIView)
    func saveFolderBookmark(_ url: URL, forPane title: String, defaults: UserDefaults)
}

@MainActor enum CommanderPlatform {
#if targetEnvironment(macCatalyst)
    static let current: CommanderPlatformAdapter = MacCatalystPlatformAdapter()
#else
    static let current: CommanderPlatformAdapter = IOSPlatformAdapter()
#endif
}

#if targetEnvironment(macCatalyst)
@MainActor final class MacCatalystPlatformAdapter: CommanderPlatformAdapter {
    let supportsFolderTabs = true
    let supportsDirectFilesystemAccess = true

    func formatWindowTitle(profileName: String?, location: String?) -> String {
        var title = "OpenCommander"
        if let profileName, !profileName.isEmpty {
            title += " [\(profileName)]"
        }
        if let location, !location.isEmpty {
            title += " — \(location)"
        }
        return title
    }

    func applyWindowTitle(_ title: String, in view: UIView) {
        guard let windowScene = view.window?.windowScene, windowScene.title != title else { return }
        windowScene.title = title
    }

    func saveFolderBookmark(_ url: URL, forPane title: String, defaults: UserDefaults) {
        defaults.set(url.path, forKey: "folder_path_pane_\(title)")
        do {
            let data = try url.bookmarkData(
                options: [.withSecurityScope],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            defaults.set(data, forKey: "folder_bookmark_pane_\(title)")
        } catch {
            // Unsandboxed Developer ID builds can still restore the raw path. App Sandbox
            // builds need the security-scoped bookmark and will fail closed if it is absent.
        }
    }
}
#else
@MainActor final class IOSPlatformAdapter: CommanderPlatformAdapter {
    let supportsFolderTabs = false
    let supportsDirectFilesystemAccess = false

    func formatWindowTitle(profileName: String?, location: String?) -> String {
        "OpenCommander"
    }

    func applyWindowTitle(_ title: String, in view: UIView) {}

    func saveFolderBookmark(_ url: URL, forPane title: String, defaults: UserDefaults) {
        do {
            let data = try url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
            defaults.set(data, forKey: "folder_bookmark_pane_\(title)")
            let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
            let key = "folder_security_bookmarks_v1"
            var stored = defaults.dictionary(forKey: key) as? [String: Data] ?? [:]
            stored[canonical.path] = data
            defaults.set(stored, forKey: key)
        } catch {
            // Keep existing bookmark if creation fails transiently.
        }
    }
}
#endif
