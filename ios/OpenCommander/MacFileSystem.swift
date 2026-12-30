import Foundation

struct DesktopLocationPreference: Codable {
    var path: String
    var name: String
    var enabled: Bool
    var custom: Bool
    var bookmark: Data?
    var visibilityConfigured: Bool?
}

#if os(macOS) || targetEnvironment(macCatalyst)
/// Main-queue owned. Resolving a saved network bookmark must never hold up
/// drawing unrelated locations. Each accepted result owns its balanced scope.
final class DesktopLocationBookmarkCache {
    private struct Key: Hashable { let path: String; let bookmark: Data }
    private final class Lease {
        let url: URL
        private let release: (() -> Void)?
        init(_ url: URL, release: (() -> Void)?) { self.url = url; self.release = release }
        deinit { release?() }
    }
    private enum Value { case pending(UUID), ready(Lease), failed }
    private var values: [Key: Value] = [:]
    private let resolve: (Data) throws -> URL
    private let start: (URL) -> Bool
    private let stop: (URL) -> Void
    init(resolve: @escaping (Data) throws -> URL = { data in
        var stale = false
        return try URL(resolvingBookmarkData: data, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
    }, start: @escaping (URL) -> Bool = { $0.startAccessingSecurityScopedResource() },
       stop: @escaping (URL) -> Void = { $0.stopAccessingSecurityScopedResource() }) {
        self.resolve = resolve; self.start = start; self.stop = stop
    }
    private func key(_ entry: DesktopLocationPreference) -> Key? {
        guard entry.custom, entry.enabled, !entry.path.hasPrefix("remote://"), !entry.path.hasPrefix("cloud://"),
              let bookmark = entry.bookmark else { return nil }
        return Key(path: entry.path, bookmark: bookmark)
    }
    func url(for entry: DesktopLocationPreference) -> URL? {
        guard let key = key(entry), case .ready(let lease) = values[key] else { return nil }
        return lease.url
    }
    func isPreparing(_ entry: DesktopLocationPreference) -> Bool {
        guard let key = key(entry), case .pending = values[key] else { return false }
        return true
    }
    func retryFailures() { values = values.filter { if case .failed = $0.value { return false }; return true } }
    func prepare(_ entries: [DesktopLocationPreference], changed: @escaping (String, URL?) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        let wanted = Set(entries.compactMap(key))
        values = values.filter { wanted.contains($0.key) }
        for key in wanted where values[key] == nil {
            let token = UUID(); values[key] = .pending(token)
            let resolve = resolve, start = start, stop = stop
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let lease: Lease?
                if let url = try? resolve(key.bookmark) {
                    let scoped = start(url)
                    lease = Lease(url, release: scoped ? { stop(url) } : nil)
                } else { lease = nil }
                DispatchQueue.main.async { [weak self] in
                    guard let self, case .pending(let current) = self.values[key], current == token else { return }
                    self.values[key] = lease.map(Value.ready) ?? .failed
                    changed(key.path, lease?.url)
                }
            }
        }
    }
}
#endif

enum DesktopLocationPreferences {
    fileprivate static func lexicalPathComponents(_ path: String) -> [Substring] {
        var components: [Substring] = []
        for component in path.split(separator: "/") {
            if component == ".." { _ = components.popLast() }
            else if component != "." { components.append(component) }
        }
        return components
    }

    fileprivate static func mountPathComponents(_ path: String) -> ArraySlice<Substring> {
        let components = lexicalPathComponents(path)
        if components.count > 1, components[0] == "private", ["tmp", "var", "etc"].contains(components[1]) {
            return components.dropFirst()
        }
        return components[...]
    }

    fileprivate static func mountPath(_ path: String) -> String {
        "/" + mountPathComponents(path).joined(separator: "/")
    }

    /// Refresh eligibility only, not access or transfer authority. Compare
    /// complete path components without probing a potentially offline volume.
    static func containsDirectory(_ directory: URL, originalPath: String, resolvedURL: URL) -> Bool {
        guard directory.isFileURL, resolvedURL.isFileURL, originalPath.hasPrefix("/") else { return false }
        let path = mountPathComponents(directory.path)
        return [originalPath, resolvedURL.path].contains { root in
            path.starts(with: mountPathComponents(root))
        }
    }
    static func reordered(_ entries: [DesktopLocationPreference], visible: [DesktopLocationPreference],
                          source: String, target: String, before: Bool) -> [DesktopLocationPreference]? {
        let paths = visible.map(\.path)
        guard source != target, Set(paths).count == paths.count, paths.contains(source), paths.contains(target),
              Set(entries.map(\.path)).count == entries.count else { return nil }
        var result = entries
        for entry in visible where !result.contains(where: { $0.path == entry.path }) { result.append(entry) }
        guard let old = result.firstIndex(where: { $0.path == source }) else { return nil }
        let moved = result.remove(at: old)
        guard let index = result.firstIndex(where: { $0.path == target }) else { return nil }
        result.insert(moved, at: index + (before ? 0 : 1))
        return result
    }
    static let oneDriveOnlinePath = "onedrive://online"
    static let connectedIPhonesPath = "device://iphone"
    static func load(from defaults: UserDefaults = .commander) -> [DesktopLocationPreference] {
        guard let data = defaults.data(forKey: "desktop_locations_v1") else { return [] }
        return (try? JSONDecoder().decode([DesktopLocationPreference].self, from: data)) ?? []
    }

    static func save(_ entries: [DesktopLocationPreference], to defaults: UserDefaults = .commander) {
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: "desktop_locations_v1") }
    }
}

#if targetEnvironment(macCatalyst)
import UIKit

/// Only an app-local location token can reorder the bar. File URL/provider
/// drags never become location preferences or move their underlying folders.
@MainActor final class DesktopLocationBarInteraction: NSObject, UIDragInteractionDelegate, UIDropInteractionDelegate, UIContextMenuInteractionDelegate {
    private final class Token {
        weak var owner: DesktopLocationBarInteraction?
        let path: String
        init(_ owner: DesktopLocationBarInteraction, _ path: String) { self.owner = owner; self.path = path }
    }
    private weak var stack: UIStackView?
    private weak var scroll: UIScrollView?
    private var buttons: [(String, UIButton)] = []
    private var ejectablePaths: Set<String> = []
    private let indicator = UIView()
    private var scrolling: Timer?
    private var session: UIDropSession?
    private var activationAfter = Date.distantPast
    private(set) var isDragging = false
    var allowsActivation: Bool { !isDragging && Date() >= activationAfter }
    var moved: ((String, String, Bool) -> Void)?
    var editRequested: ((String) -> Void)?
    var cloudPropertiesRequested: ((String) -> Void)?
    var ejectRequested: ((String) -> Void)?
    var openInOtherPaneRequested: ((String) -> Void)?
    var openInNewTabRequested: ((String) -> Void)?
    var hideRequested: ((String) -> Void)?
    var ended: (() -> Void)?
    init(stack: UIStackView, scroll: UIScrollView) {
        self.stack = stack; self.scroll = scroll; super.init()
        indicator.backgroundColor = .systemBlue; indicator.isHidden = true; indicator.isUserInteractionEnabled = false
        stack.addSubview(indicator); stack.addInteraction(UIDropInteraction(delegate: self))
    }
    func configure(_ values: [(String, UIButton)], ejectablePaths: Set<String>) {
        guard !isDragging else { return }
        buttons = values
        self.ejectablePaths = ejectablePaths
        for (index, value) in values.enumerated() {
            let (path, button) = value
            let drag = UIDragInteraction(delegate: self); drag.isEnabled = true; button.addInteraction(drag)
            button.addInteraction(UIContextMenuInteraction(delegate: self))
            var actions: [UIAccessibilityCustomAction] = []
            if index > 0 {
                actions.append(UIAccessibilityCustomAction(name: L10n.get("location_move_left")) { [weak self] _ in self?.step(path, -1) ?? false })
            }
            if index + 1 < values.count {
                actions.append(UIAccessibilityCustomAction(name: L10n.get("location_move_right")) { [weak self] _ in self?.step(path, 1) ?? false })
            }
            actions.append(UIAccessibilityCustomAction(name: L10n.get("location_edit")) { [weak self] _ in self?.edit(path) ?? false })
            if ejectablePaths.contains(path) {
                actions.append(UIAccessibilityCustomAction(name: L10n.get("eject_volume")) { [weak self] _ in
                    self?.eject(path) ?? false
                })
            }
            button.accessibilityCustomActions = actions
        }
    }
    private func edit(_ path: String) -> Bool {
        guard !isDragging, buttons.contains(where: { $0.0 == path }), let editRequested else { return false }
        editRequested(path)
        return true
    }
    private func eject(_ path: String) -> Bool {
        guard !isDragging, ejectablePaths.contains(path), let ejectRequested else { return false }
        ejectRequested(path)
        return true
    }
    private func step(_ path: String, _ delta: Int) -> Bool {
        guard !isDragging, let index = buttons.firstIndex(where: { $0.0 == path }), buttons.indices.contains(index + delta) else { return false }
        moved?(path, buttons[index + delta].0, delta < 0); return true
    }
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard !isDragging, let index = buttons.firstIndex(where: { $0.1 === interaction.view }) else { return nil }
        let path = buttons[index].0
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            var actions: [UIMenuElement] = []
            var openActions: [UIAction] = []
            if let openOther = self.openInOtherPaneRequested, path != DesktopLocationPreferences.connectedIPhonesPath {
                openActions.append(UIAction(title: L10n.get("location_open_other_pane"), image: UIImage(systemName: "rectangle.split.2x1")) { _ in
                    openOther(path)
                })
            }
            let isLocalPath = path.hasPrefix("/")
            if isLocalPath, let openTab = self.openInNewTabRequested {
                openActions.append(UIAction(title: L10n.get("location_open_new_tab"), image: UIImage(systemName: "plus.rectangle.on.rectangle")) { _ in
                    openTab(path)
                })
            }
            if !openActions.isEmpty {
                actions.append(UIMenu(options: .displayInline, children: openActions))
            }
            actions.append(UIMenu(options: .displayInline, children: [
                UIAction(title: L10n.get("location_move_left"), image: UIImage(systemName: "arrow.left"), attributes: index == 0 ? .disabled : []) { [weak self] _ in _ = self?.step(path, -1) },
                UIAction(title: L10n.get("location_move_right"), image: UIImage(systemName: "arrow.right"), attributes: index == self.buttons.count - 1 ? .disabled : []) { [weak self] _ in _ = self?.step(path, 1) }
            ]))
            var manageActions: [UIAction] = [
                UIAction(title: L10n.get("location_edit"), image: UIImage(systemName: "pencil")) { [weak self] _ in _ = self?.edit(path) }
            ]
            if let properties = self.cloudPropertiesRequested,
               path == DesktopLocationPreferences.oneDriveOnlinePath || path.hasPrefix("cloud://") {
                manageActions.insert(UIAction(title: L10n.get("cloud_properties"), image: UIImage(systemName: "info.circle")) { _ in
                    properties(path)
                }, at: 0)
            }
            if let hide = self.hideRequested {
                manageActions.append(UIAction(title: L10n.get("location_hide_from_bar"), image: UIImage(systemName: "eye.slash")) { _ in
                    hide(path)
                })
            }
            actions.append(UIMenu(options: .displayInline, children: manageActions))
            if self.ejectablePaths.contains(path) {
                actions.append(UIAction(title: L10n.get("eject_volume"), image: UIImage(systemName: "eject.fill")) { [weak self] _ in
                    _ = self?.eject(path)
                })
            }
            return UIMenu(children: actions)
        }
    }
    func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
        guard let entry = buttons.first(where: { $0.1 === interaction.view }) else { return [] }
        isDragging = true; session.localContext = self
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: FileDropTransfer.locationReorderType, visibility: .ownProcess) { completion in
            completion(Data([1]), nil); return nil
        }
        let item = UIDragItem(itemProvider: provider)
        item.localObject = Token(self, entry.0); return [item]
    }
    func dragInteraction(_ interaction: UIDragInteraction, sessionIsRestrictedToDraggingApplication session: UIDragSession) -> Bool { true }
    func dragInteraction(_ interaction: UIDragInteraction, sessionAllowsMoveOperation session: UIDragSession) -> Bool { true }
    func dragInteraction(_ interaction: UIDragInteraction, session: UIDragSession, didEndWith operation: UIDropOperation) {
        stopTracking(); isDragging = false; activationAfter = Date().addingTimeInterval(0.3); ended?()
    }
    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        session.items.count == 1 && (session.items.first?.localObject as? Token)?.owner === self
    }
    private func target(_ session: UIDropSession) -> (String, Bool, CGFloat)? {
        guard let stack, !buttons.isEmpty else { return nil }
        let x = session.location(in: stack).x
        var end: (String, Bool, CGFloat)?
        for (path, button) in buttons {
            // A volume and its eject control occupy one position in the bar.
            let item = button.superview === stack ? button : button.superview ?? button
            let frame = item.convert(item.bounds, to: stack)
            end = (path, false, frame.maxX)
            guard x < frame.maxX else { continue }
            let before = x < frame.midX
            return (path, before, before ? frame.minX : frame.maxX)
        }
        return end
    }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        guard dropInteraction(interaction, canHandle: session), let stack, let target = target(session) else { return UIDropProposal(operation: .forbidden) }
        self.session = session; indicator.isHidden = false
        indicator.frame = CGRect(x: target.2 - 2, y: 0, width: 3, height: stack.bounds.height)
        stack.bringSubviewToFront(indicator)
        if scrolling == nil {
            scrolling = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let scroll = self.scroll, let session = self.session else { return }
                    let x = session.location(in: scroll).x - scroll.contentOffset.x
                    let delta: CGFloat = x < 24 ? -10 : x > scroll.bounds.width - 24 ? 10 : 0
                    let limit = max(0, scroll.contentSize.width - scroll.bounds.width)
                    if delta != 0 { scroll.setContentOffset(CGPoint(x: max(0, min(limit, scroll.contentOffset.x + delta)), y: 0), animated: false) }
                }
            }
            if let scrolling { RunLoop.main.add(scrolling, forMode: .common) }
        }
        return UIDropProposal(operation: .move)
    }
    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        guard dropInteraction(interaction, canHandle: session), let source = session.items.first?.localObject as? Token,
              let target = target(session) else { return }
        moved?(source.path, target.0, target.1); stopTracking()
    }
    private func stopTracking() { indicator.isHidden = true; scrolling?.invalidate(); scrolling = nil; session = nil }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: UIDropSession) { stopTracking() }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) { stopTracking() }
}
#endif

#if targetEnvironment(macCatalyst) || os(macOS)
import Darwin
import CryptoKit

/// A mount can supply local discovery evidence. Transfer verification also
/// requires a matching, previously authorized OpenCommander connection.
enum ExternalRclonePlaces {
    struct Invocation {
        let mountPath: String?
        let serverPort: UInt16?
        let remote: String
        let configPaths: [String]
        let drivesWholeRemote: Bool
        let cacheDirectory: String?

        init?(_ arguments: [String], hasRcloneEnvironment: Bool, executable: String? = nil,
              home: String? = nil, xdgConfigHome: String? = nil) {
            guard !hasRcloneEnvironment, arguments.count >= 4,
                  URL(fileURLWithPath: arguments[0]).lastPathComponent == "rclone" else { return nil }
            let mountCommands: Set<String> = ["mount", "cmount", "nfsmount"]
            let safeFlags: Set<String> = ["--read-only", "--daemon", "--no-modtime", "--no-checksum",
                                          "--use-json-log", "--log-file-compress", "-v", "-vv", "-q"]
            // These flags adjust presentation, logging or cache timing.
            // Any unrecognized option could change the selected namespace.
            let safeValues: Set<String> = ["--config", "--cache-dir", "--addr", "--bwlimit", "--vfs-cache-mode", "--vfs-write-back",
                                           "--vfs-cache-max-age", "--vfs-cache-max-size", "--vfs-cache-min-free-space",
                                           "--vfs-cache-poll-interval", "--dir-cache-time", "--poll-interval", "--attr-timeout",
                                           "--daemon-wait", "--daemon-timeout", "--log-level", "--log-file", "--log-format",
                                           "--log-file-max-age", "--log-file-max-size", "--log-file-max-backups", "--volname", "--devname",
                                           "--file-perms", "--dir-perms", "--retries", "--low-level-retries", "--timeout"]
            var config: String?
            var cache: String?
            var cacheMode: String?
            var ambiguousCache = false
            var endpoint: (remote: String, mount: String?)?
            var address: String?
            var ambiguousAddress = false
            var index = 1
            while index < arguments.count {
                let argument = arguments[index]
                if endpoint == nil, mountCommands.contains(argument) {
                    guard index + 2 < arguments.count, arguments[index + 2].hasPrefix("/") else { return nil }
                    endpoint = (arguments[index + 1], arguments[index + 2])
                    index += 3
                    continue
                }
                if endpoint == nil, argument == "serve" {
                    guard index + 2 < arguments.count, arguments[index + 1] == "nfs" else { return nil }
                    endpoint = (arguments[index + 2], nil)
                    index += 3
                    continue
                }
                let parts = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard let option = parts.first.map(String.init) else { return nil }
                index += 1
                if safeFlags.contains(option), parts.count == 1 { continue }
                if argument == "--ask-password=false" { continue }
                guard safeValues.contains(option) else { return nil }
                let value: String
                if parts.count == 2 { value = String(parts[1]) }
                else {
                    guard index < arguments.count, !arguments[index].hasPrefix("-") else { return nil }
                    value = arguments[index]; index += 1
                }
                guard !value.isEmpty else { return nil }
                if option == "--config" {
                    guard config == nil, value.hasPrefix("/"), value.utf8.count < 1024 else { return nil }
                    config = value
                } else if option == "--cache-dir" {
                    ambiguousCache = ambiguousCache || cache != nil
                    cache = value
                } else if option == "--vfs-cache-mode" {
                    ambiguousCache = ambiguousCache || cacheMode != nil
                    cacheMode = value
                } else if option == "--addr" {
                    ambiguousAddress = ambiguousAddress || address != nil
                    address = value
                }
            }
            guard let endpoint, let separator = endpoint.remote.firstIndex(of: ":") else { return nil }
            let remote = String(endpoint.remote[..<separator])
            guard remote.range(of: #"^[A-Za-z0-9][A-Za-z0-9_. -]{0,127}$"#, options: .regularExpression) != nil else { return nil }
            if let config {
                self.configPaths = [config]
            } else {
                guard let executable, executable.hasPrefix("/"),
                      let home, home.hasPrefix("/"),
                      xdgConfigHome?.hasPrefix("/") != false else { return nil }
                let portable = (executable as NSString).deletingLastPathComponent + "/rclone.conf"
                let standard = home + "/.config/rclone/rclone.conf"
                let xdg = xdgConfigHome.map { $0 + "/rclone/rclone.conf" }
                self.configPaths = [portable, xdg, standard, home + "/.rclone.conf"].compactMap { $0 }
            }
            if let path = endpoint.mount {
                mountPath = DesktopLocationPreferences.mountPath(path)
                serverPort = nil
            } else {
                let prefix = "127.0.0.1:"
                guard !ambiguousAddress, let address, address.hasPrefix(prefix),
                      let port = UInt16(address.dropFirst(prefix.count)), port > 0,
                      address == prefix + String(port) else { return nil }
                mountPath = nil
                serverPort = port
            }
            self.remote = remote
            self.drivesWholeRemote = endpoint.remote == remote + ":"
            self.cacheDirectory = !ambiguousCache && ["full", "writes"].contains(cacheMode ?? "") &&
                cache?.hasPrefix("/") == true ? cache : nil
        }

        private enum ConfigurationRead { case absent, refused, contents(String) }

        func provider() -> String? { selectedConfiguration()?.kind }
        private func selectedConfiguration() -> (kind: String, path: String, contents: String)? {
            for path in configPaths {
                switch readConfiguration(path) {
                case .absent: continue
                case .refused: return nil
                case .contents(let text):
                    return provider(in: text).map { ($0, ExternalRclonePlaces.darwinAliasPath(path), text) }
                }
            }
            return nil
        }

        func googleReadback(relativePath: String) -> GoogleReadback? {
            guard mountPath != nil, drivesWholeRemote, let cacheDirectory,
                  remote.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil,
                  let config = selectedConfiguration(), config.kind == "drive",
                  let stamps = ExternalRclonePlaces.uncachedEntry(cacheDirectory: cacheDirectory, remote: remote, path: relativePath) else { return nil }
            return GoogleReadback(remote: remote, config: config.path,
                digest: Data(SHA256.hash(data: Data(config.contents.utf8))), relativePath: relativePath, cacheStamps: stamps)
        }
        private func readConfiguration(_ configPath: String) -> ConfigurationRead {
            // Open each parent without following symbolic links. Accept the
            // Darwin /var, /tmp and /etc aliases without resolving other paths.
            let path = ExternalRclonePlaces.darwinAliasPath(configPath)
            let components = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
            guard let last = components.last,
                  components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  HostFileSystem.isOnCachedLocalMount(path) else { return .refused }
            var parent = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard parent >= 0 else { return .refused }
            defer { close(parent) }
            for part in components.dropLast() {
                let child = openat(parent, String(part), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { return errno == ENOENT ? .absent : .refused }
                close(parent); parent = child
                guard Self.isLocalVolume(parent) else { return .refused }
            }
            func isPrivateRegularFile(_ info: stat) -> Bool {
                info.st_mode & S_IFMT == S_IFREG && info.st_uid == geteuid() &&
                    info.st_nlink == 1 && info.st_mode & 0o077 == 0 &&
                    info.st_size > 0 && info.st_size <= 1_048_576
            }
            var entry = stat()
            guard fstatat(parent, String(last), &entry, AT_SYMLINK_NOFOLLOW) == 0 else {
                return errno == ENOENT ? .absent : .refused
            }
            guard isPrivateRegularFile(entry) else { return .refused }
            let descriptor = openat(parent, String(last), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else { return .refused }
            let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            var before = stat(), after = stat()
            guard Self.isLocalVolume(descriptor), fstat(descriptor, &before) == 0, isPrivateRegularFile(before),
                  before.st_dev == entry.st_dev, before.st_ino == entry.st_ino,
                  let data = try? file.read(upToCount: Int(before.st_size) + 1), data.count == before.st_size,
                  fstat(descriptor, &after) == 0, after.st_size == before.st_size,
                  after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec, after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
                  after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec, after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec,
                  let text = String(data: data, encoding: .utf8) else { return .refused }
            return .contents(text)
        }
        private func provider(in text: String) -> String? {
            var selected = false, found = false
            var provider: String?
            var services: [String] = []
            for raw in text.split(whereSeparator: \.isNewline) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("["), line.hasSuffix("]") {
                    selected = String(line.dropFirst().dropLast()) == remote
                    if selected { guard !found else { return nil }; found = true }
                } else if selected, let equal = line.firstIndex(of: "=") {
                    let key = line[..<equal].trimmingCharacters(in: .whitespaces)
                    switch key {
                    case "type":
                        guard provider == nil else { return nil }
                        provider = line[line.index(after: equal)...].trimmingCharacters(in: .whitespaces)
                    case "service":
                        services.append(line[line.index(after: equal)...].trimmingCharacters(in: .whitespaces))
                    default: break
                    }
                }
            }
            guard provider != "iclouddrive" || services.isEmpty || services == ["drive"] else { return nil }
            return provider.flatMap { ["drive", "onedrive", "dropbox", "iclouddrive"].contains($0) ? $0 : nil }
        }

        private static func isLocalVolume(_ descriptor: Int32) -> Bool {
            // The cached mount list is a preflight. Use the opened descriptors
            // to catch a nonlocal mount appearing after that snapshot.
            var volume = statfs()
            return fstatfs(descriptor, &volume) == 0 && volume.f_flags & UInt32(MNT_LOCAL) != 0
        }
    }

    private static func darwinAliasPath(_ path: String) -> String {
        for alias in ["/tmp", "/var", "/etc"] where path == alias || path.hasPrefix(alias + "/") {
            return "/private" + path
        }
        return path
    }

    struct GoogleReadback: Equatable {
        let remote: String, config: String
        let digest: Data
        let relativePath: String
        let cacheStamps: [[String]]
    }

    // Stamp every opened parent. A write that appears and disappears while
    // the server request is in flight still changes a directory's stamp.
    private static func uncachedEntry(cacheDirectory: String, remote: String, path: String) -> [[String]]? {
        let cache = darwinAliasPath(cacheDirectory)
        let base = cache.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
        let leaf = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard cache.hasPrefix("/"), !base.isEmpty, !leaf.isEmpty,
              (base + leaf).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }),
              HostFileSystem.isOnCachedLocalMount(cache) else { return nil }
        func stamp(_ subtree: String) -> [String]? {
            var directory = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard directory >= 0 else { return nil }
            defer { close(directory) }
            let prefix = base + [subtree, remote]
            var stamps: [String] = []
            for (offset, component) in (prefix + leaf).enumerated() {
                var entry = stat()
                let result = fstatat(directory, component, &entry, AT_SYMLINK_NOFOLLOW)
                if result != 0 {
                    guard errno == ENOENT, offset >= prefix.count else { return nil }
                    return stamps + ["absent:" + String(offset)]
                }
                guard offset < prefix.count + leaf.count - 1, entry.st_mode & S_IFMT == S_IFDIR else { return nil }
                let next = openat(directory, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { return nil }
                close(directory); directory = next
                var info = stat(), volume = statfs()
                guard fstat(directory, &info) == 0, info.st_dev == entry.st_dev, info.st_ino == entry.st_ino,
                      fstatfs(directory, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 else { return nil }
                if offset >= base.count - 1 {
                    guard info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else { return nil }
                    stamps.append("\(info.st_dev):\(info.st_ino):\(info.st_ctimespec.tv_sec):\(info.st_ctimespec.tv_nsec):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec)")
                }
            }
            return nil
        }
        guard let data = stamp("vfs"), let metadata = stamp("vfsMeta") else { return nil }
        return [data, metadata]
    }

    static func providers(for mountPaths: Set<Data>) -> [Data: String] {
        invocations(for: mountPaths, includeServedNFS: true).compactMapValues { $0.count == 1 ? $0[0].provider() : nil }
    }

    private static func invocations(for mountPaths: Set<Data>, includeServedNFS: Bool = false) -> [Data: [Invocation]] {
        guard !mountPaths.isEmpty else { return [:] }
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        let stride = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0,
              size > 0, size < 16 * 1024 * 1024 else { return [:] }
        var processes = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 32)
        size = processes.count * stride
        let status = processes.withUnsafeMutableBytes { sysctl(&mib, UInt32(mib.count), $0.baseAddress, &size, nil, 0) }
        guard status == 0 else { return [:] }
        var candidates: [Data: [Invocation]] = [:]
        var servers: [UInt16: [Invocation]] = [:]
        for process in processes.prefix(size / stride) where process.kp_eproc.e_ucred.cr_uid == geteuid() {
            var command = process.kp_proc.p_comm
            let isRclone = withUnsafeBytes(of: &command) { $0.prefix { $0 != 0 }.elementsEqual("rclone".utf8) }
            guard isRclone, let invocation = invocation(pid: process.kp_proc.p_pid) else { continue }
            if let path = invocation.mountPath {
                let key = Data(path.utf8)
                if mountPaths.contains(key) { candidates[key, default: []].append(invocation) }
            } else if includeServedNFS, let port = invocation.serverPort {
                servers[port, default: []].append(invocation)
            }
        }
        if !servers.isEmpty {
            for path in mountPaths {
                guard let decoded = String(data: path, encoding: .utf8),
                      let port = VolumeIdentity.loopbackNFSServerPort(at: URL(fileURLWithPath: decoded)),
                      let matching = servers[port] else { continue }
                candidates[path, default: []].append(contentsOf: matching)
            }
        }
        return candidates
    }

#if targetEnvironment(macCatalyst)
    static func verifyGoogleReadback(_ file: URL, expectedSize: Int64, digest: Data,
                                     check: () throws -> Void) throws -> Bool? {
        guard !Thread.isMainThread, let bridge = DesktopBridge.shared else { return nil }
        func facts() -> (GoogleReadback, Data)? {
            var info = statfs()
            guard statfs(file.path, &info) == 0, info.f_owner == geteuid() else { return nil }
            func string<T>(_ field: T) -> String {
                withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            }
            let mount = string(info.f_mntonname), type = string(info.f_fstypename), source = string(info.f_mntfromname)
            let root = DesktopLocationPreferences.mountPath(mount)
            let path = DesktopLocationPreferences.mountPath(file.path)
            let prefix = root + "/"
            let key = Data(root.utf8)
            let localNFS = type == "nfs" && ["localhost:/", "127.0.0.1:/", "[::1]:/"].contains { source.hasPrefix($0) }
            guard localNFS || ["macfuse","osxfuse","fusefs","fuse.rclone"].contains(type),
                  mount.hasPrefix("/"), path.utf8.starts(with: prefix.utf8),
                  let matches = invocations(for: [key])[key], matches.count == 1 else { return nil }
            let relative = String(decoding: path.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
            guard let proof = matches[0].googleReadback(relativePath: relative) else { return nil }
            return (proof, withUnsafeBytes(of: info.f_fsid) { Data($0) })
        }
        guard let (proof, session) = facts() else { return nil }
        let profiles = CloudConnection.load().filter {
            $0.kind == "drive" && $0.root.isEmpty && $0.remote == proof.remote && darwinAliasPath($0.configPath) == proof.config
        }
        guard profiles.count == 1, let profile = profiles.first else { return nil }
        let deadline = DispatchTime.now() + 20
        let connection = try JSONEncoder().encode(profile)
        final class Response: @unchecked Sendable {
            // Written by the one reply before signaling, read only after wait succeeds.
            var data: Data?
        }
        func request(_ operation: String) throws -> Data? {
            try check()
            guard DispatchTime.now() < deadline else { return nil }
            let id = UUID().uuidString
            let ready = DispatchSemaphore(value: 0)
            let response = Response()
            bridge.cloudOperation(id, connection: connection, operation: operation, path: proof.relativePath,
                                  destination: nil, localURL: nil) { data, error in
                if error == nil { response.data = data }
                ready.signal()
            }
            do {
                while ready.wait(timeout: min(deadline, .now() + 0.05)) == .timedOut {
                    try check()
                    if DispatchTime.now() >= deadline { bridge.cancelCloudOperation(id); return nil }
                }
                try check()
            } catch {
                bridge.cancelCloudOperation(id)
                throw error
            }
            guard let data = response.data, data.count <= 1024 * 1024 else { return nil }
            return data
        }
        func authority() throws -> CloudStorageRoot? {
            guard let data = try request("storage-entry"), let value = try? JSONDecoder().decode(CloudStorageRoot.self, from: data),
                  (try? value.validate()) != nil, value.entryExists == true, value.entryIsDirectory == false,
                  value.components.last?.utf8.elementsEqual(file.lastPathComponent.utf8) == true else { return nil }
            return value
        }
        guard let approved = try authority(), let data = try request("stat"),
              let row = try? JSONDecoder().decode(RcloneListingItem.self, from: data),
              (try? row.validate()) != nil, !row.IsDir, row.Size == expectedSize,
              row.Name.utf8.elementsEqual(file.lastPathComponent.utf8),
              let id = row.ID, GoogleDriveStorageResolver.validID(id), id == approved.entryProviderID,
              let hex = row.Hashes?["sha256"], hex.utf8.count == 64,
              hex.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              try authority() == approved,
              let (current, currentSession) = facts(), current == proof, currentSession == session,
              CloudConnection.load().contains(profile) else { return nil }
        return hex.lowercased() == digest.map { String(format: "%02x", $0) }.joined()
    }
#endif

    private static func invocation(pid: pid_t) -> Invocation? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var bytes = [UInt8](repeating: 0, count: 256 * 1024)
        var size = bytes.count
        guard bytes.withUnsafeMutableBytes({ sysctl(&mib, UInt32(mib.count), $0.baseAddress, &size, nil, 0) }) == 0,
              size > MemoryLayout<Int32>.size else { return nil }
        let count = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        guard (4...128).contains(count) else { return nil }
        let contents = bytes[MemoryLayout<Int32>.size..<size]
        guard let end = contents.firstIndex(of: 0),
              let executable = String(bytes: contents[..<end], encoding: .utf8),
              URL(fileURLWithPath: executable).lastPathComponent == "rclone" else { return nil }
        let strings = contents[end...].drop(while: { $0 == 0 }).split(separator: 0, omittingEmptySubsequences: false)
        let args = strings.prefix(count).compactMap { String(bytes: $0, encoding: .utf8) }
        guard args.count == count, strings.count > count else { return nil }
        let hasOverride = strings.dropFirst(count).contains { $0.starts(with: "RCLONE_".utf8) }
        func environmentValue(_ name: String) -> String? {
            let prefix = (name + "=").utf8
            return strings.dropFirst(count).first(where: { $0.starts(with: prefix) })
                .flatMap { String(bytes: $0.dropFirst(prefix.count), encoding: .utf8) }
        }
        let home = environmentValue("HOME").flatMap { $0.isEmpty ? nil : $0 }
            ?? getpwuid(geteuid())?.pointee.pw_dir.flatMap { String(validatingUTF8: $0) }
        let xdg = environmentValue("XDG_CONFIG_HOME").flatMap { $0.isEmpty ? nil : $0 }
        return Invocation(args, hasRcloneEnvironment: hasOverride, executable: executable, home: home, xdgConfigHome: xdg)
    }
}

/// Display/navigation metadata only; never a transfer or write authorization.
struct DesktopLocationOpenMetadata {
    let treePath: String
    let volumeName: String
    let volumeFormat: String?
    let writable: Bool
    static func read(_ url: URL) -> Self? {
        guard HostFileSystem.isDirectory(url) else { return nil }
        return readDirectoryMetadata(url, treePath: resolvedTreePath(url))
    }
    static func navigationFolder(_ url: URL, openContainingFolderIfNeeded: Bool) -> (URL, Self)? {
        let folder = NativeDirectoryContents.browserPath(url)
        if let metadata = read(folder) { return (folder, metadata) }
        guard openContainingFolderIfNeeded else { return nil }
        let parent = NativeDirectoryContents.browserPath(folder.deletingLastPathComponent())
        return read(parent).map { (parent, $0) }
    }
    static func readDirectoryMetadata(_ url: URL, treePath: String) -> Self {
        let values = try? url.resourceValues(forKeys: [.volumeNameKey, .volumeLocalizedFormatDescriptionKey, .volumeIsReadOnlyKey])
        return .init(treePath: treePath, volumeName: values?.volumeName ?? url.lastPathComponent,
                     volumeFormat: values?.volumeLocalizedFormatDescription,
                     writable: HostFileSystem.hasWritableVolumeAccess(url, values: values))
    }
    static func resolvedTreePath(_ url: URL) -> String {
        guard let pointer = realpath(url.path, nil) else { return url.standardizedFileURL.path }
        defer { free(pointer) }
        return String(cString: pointer)
    }
    var status: String {
        HostFileSystem.volumeStatus(name: volumeName, format: volumeFormat, writable: writable)
    }
}

enum DesktopTypedPathTarget: Equatable {
    case directory(treePath: String), archive, missing, notFolder

    static func read(_ url: URL, supportsArchive: (String) -> Bool) -> Self {
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) else { return .missing }
        if directory.boolValue { return .directory(treePath: DesktopLocationOpenMetadata.resolvedTreePath(url)) }
        return supportsArchive(url.lastPathComponent) ? .archive : .notFolder
    }
}

/// Owns its access until the main queue accepts the folder. A result
/// discarded after more recent navigation releases its scope automatically.
final class DesktopPreparedFolder {
    let url: URL
    let treePath: String
    let renewedBookmark: (path: String, data: Data)?
    private var scope: URL?

    private init(url: URL, scope: URL? = nil, renewedBookmark: (path: String, data: Data)? = nil) {
        self.url = url
        self.treePath = DesktopLocationOpenMetadata.resolvedTreePath(url)
        self.scope = scope
        self.renewedBookmark = renewedBookmark
    }

    deinit { scope?.stopAccessingSecurityScopedResource() }

    func takeScope() -> URL? {
        defer { scope = nil }
        return scope
    }

    static func requested(_ url: URL, isOpenable: (URL) -> Bool) -> DesktopPreparedFolder? {
        let scoped = url.startAccessingSecurityScopedResource()
        let folder = NativeDirectoryContents.browserPath(url)
        guard isOpenable(folder) else {
            if scoped { url.stopAccessingSecurityScopedResource() }
            return nil
        }
        return DesktopPreparedFolder(url: folder, scope: scoped ? url : nil)
    }

    static func saved(visitedPath: String?, storedPath: String?, bookmark: Data?) -> DesktopPreparedFolder? {
        func visited() -> URL? {
            guard let visitedPath else { return nil }
            let candidate = NativeDirectoryContents.browserPath(URL.nativeFileURL(visitedPath, isDirectory: true))
            return HostFileSystem.isDirectory(candidate) ? candidate : nil
        }
        if let bookmark {
            var stale = false
            if let root = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI],
                                   relativeTo: nil, bookmarkDataIsStale: &stale) {
                let scoped = root.startAccessingSecurityScopedResource()
                guard HostFileSystem.isDirectory(root) else {
                    if scoped { root.stopAccessingSecurityScopedResource() }
                    return nil
                }
                let folder = visited() ?? NativeDirectoryContents.browserPath(root)
                let renewed = stale ? (try? root.bookmarkData(options: [.withSecurityScope],
                    includingResourceValuesForKeys: nil, relativeTo: nil)) : nil
                return DesktopPreparedFolder(url: folder, scope: scoped ? root : nil,
                                            renewedBookmark: renewed.map { (root.path, $0) })
            }
            // An unavailable volume must not erase the saved grant. The
            // ordinary path can still be usable independently of that grant.
        }
        if let folder = visited() { return DesktopPreparedFolder(url: folder) }
        guard let storedPath else { return nil }
        let stored = NativeDirectoryContents.browserPath(URL.nativeFileURL(storedPath, isDirectory: true))
        return HostFileSystem.isDirectory(stored) ? DesktopPreparedFolder(url: stored) : nil
    }
}

/// Main-queue owned. A slow old request cannot replace a newer destination or
/// a pane whose navigation revision changed while metadata was being read.
final class DesktopLocationPreparation {
    private var tickets: [String: UUID] = [:]
    private let read: (URL) -> DesktopLocationOpenMetadata?
    init(read: @escaping (URL) -> DesktopLocationOpenMetadata? = DesktopLocationOpenMetadata.read) { self.read = read }
    func prepare(slot: String, url: URL, isCurrent: @escaping () -> Bool,
                 completion: @escaping (DesktopLocationOpenMetadata?) -> Void) {
        let read = read
        prepare(slot: slot, read: { read(url) }, isCurrent: isCurrent, completion: completion)
    }

    func prepare<Metadata>(slot: String, read: @escaping () -> Metadata,
                           isCurrent: @escaping () -> Bool, timeout: TimeInterval = 15,
                           onTimeout: (() -> Void)? = nil, completion: @escaping (Metadata) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        let token = UUID(); tickets[slot] = token
        if let onTimeout {
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self, self.tickets[slot] == token else { return }
                self.tickets.removeValue(forKey: slot)
                if isCurrent() { onTimeout() }
            }
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let metadata = read()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.tickets[slot] == token else { return }
                self.tickets.removeValue(forKey: slot)
                guard isCurrent() else { return }
                completion(metadata)
            }
        }
    }
}
#endif

enum HostFileSystem {
    private static let providerStatusLock = NSLock()
    private static let providerStatusKey = "mac_disabled_provider_paths_v1"

#if targetEnvironment(macCatalyst) || os(macOS)
    /// Consult cached kernel metadata without contacting a mounted filesystem.
    fileprivate static func isOnCachedLocalMount(_ path: String) -> Bool {
        var mounts: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&mounts, MNT_NOWAIT)
        guard let mounts else { return false }
        defer { free(mounts) }
        guard count > 0 else { return false }
        let directory = DesktopLocationPreferences.mountPathComponents(path)
        for entry in UnsafeBufferPointer(start: mounts, count: Int(count)) where entry.f_flags & UInt32(MNT_LOCAL) == 0 {
            var name = entry.f_mntonname
            guard let mount = withUnsafeBytes(of: &name, {
                String(bytes: $0.prefix { $0 != 0 }, encoding: .utf8)
            }), mount.hasPrefix("/") else { continue }
            if directory.starts(with: DesktopLocationPreferences.mountPathComponents(mount)) {
                return false
            }
        }
        return true
    }

    /// Select a listing queue with already known paths. This does not confer access.
    static func usesRemoteDirectoryListing(_ url: URL, resolvedPath: String?, home: URL = homeDirectory) -> Bool {
        let components = DesktopLocationPreferences.mountPathComponents(resolvedPath ?? url.path)
        let path = "/" + components.joined(separator: "/")
        let homePath = "/" + DesktopLocationPreferences.mountPathComponents(home.path).joined(separator: "/")
        return isCloudStoragePath(path, homePath: homePath) || !isOnCachedLocalMount(path)
    }
#endif

    private static func isOpenNTFS(_ format: String?) -> Bool {
        guard let identifier = format?.lowercased() else { return false }
        return ["openntfs", "openntfs2"].contains {
            identifier == $0 || identifier.hasSuffix(" (" + $0 + ")")
        }
    }

    static func hasWritableVolumeAccess(_ url: URL, values: URLResourceValues?) -> Bool {
        guard values?.volumeIsReadOnly != true else { return false }
        if isOpenNTFS(values?.volumeLocalizedFormatDescription),
           let permissions = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber,
           permissions.intValue & 0o222 == 0 {
            return false
        }
        return FileManager.default.isWritableFile(atPath: url.path)
    }

#if targetEnvironment(macCatalyst) || os(macOS)
    static func isBrowsableVolumeRoot(at url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        var volume = statfs()
        guard statfs(path, &volume) == 0, volume.f_flags & UInt32(MNT_DONTBROWSE) == 0 else { return false }
        let mountPath = withUnsafeBytes(of: &volume.f_mntonname) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path == mountPath
    }
#endif

    static func volumeStatus(name: String, format: String?, writable: Bool) -> String {
        let reportedFormat = format ?? L10n.get("folder")
        // Foundation can wrap the FSKit module name in a localized unknown-format description.
        let displayFormat = isOpenNTFS(reportedFormat) ? "NTFS" : reportedFormat
        let access = L10n.get(writable ? "volume_read_write" : "volume_read_only")
        let status = L10n.get("volume_status", name, displayFormat, access)
        if !writable && displayFormat.localizedCaseInsensitiveContains("ntfs") {
            return status + " — " + L10n.get("ntfs_read_only_status")
        }
        return status
    }

    /// Discovery only reads local folder metadata. A provider's contents are
    /// coordinated when the user opens it; a disconnected provider must not
    /// hold up the complete drive list.
    private static func knownProviderDisabled(_ root: URL, defaults: UserDefaults) -> Bool {
        providerStatusLock.lock(); defer { providerStatusLock.unlock() }
        let states = defaults.dictionary(forKey: providerStatusKey) ?? [:]
        guard let recorded = states[root.standardizedFileURL.path] as? TimeInterval else { return false }
        let age = Date().timeIntervalSince1970 - recorded
        return age >= 0 && age < 300
    }
    static func noteProviderAccess(_ url: URL, error: NSError?, home: URL = homeDirectory, defaults: UserDefaults = .commander) {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let prefixes = ["Library/CloudStorage", "Library/Mobile Documents"].map { home.appendingPathComponent($0).resolvingSymlinksInPath().standardizedFileURL.path + "/" }
        var root: String?
        for prefix in prefixes where path.hasPrefix(prefix) {
            if let account = path.dropFirst(prefix.count).split(separator: "/").first { root = prefix + account }
        }
        if root == nil {
            let prefix = home.resolvingSymlinksInPath().standardizedFileURL.path + "/"
            if path.hasPrefix(prefix), let first = path.dropFirst(prefix.count).split(separator: "/").first,
               ["OneDrive", "Dropbox", "Google Drive", "Box"].contains(String(first)) || first.hasPrefix("OneDrive-") || first.hasPrefix("OneDrive - ") || first.hasPrefix("GoogleDrive-") { root = prefix + first }
        }
        guard let root, error == nil || isDisabledProvider(error!) else { return }
        providerStatusLock.lock(); defer { providerStatusLock.unlock() }
        var states = (defaults.dictionary(forKey: providerStatusKey) ?? [:]).compactMapValues { $0 as? TimeInterval }
        let now = Date().timeIntervalSince1970
        states = states.filter { now - $0.value < 300 }
        if error == nil { states.removeValue(forKey: root) } else { states[root] = now }
        if states.count > 128, let oldest = states.min(by: { $0.value < $1.value }) { states.removeValue(forKey: oldest.key) }
        defaults.set(states, forKey: providerStatusKey)
    }
    static func coordinatedRead<T>(at url: URL, _ read: (URL) throws -> T) throws -> T {
        let scope = url.startAccessingSecurityScopedResource()
        defer { if scope { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { coordinatedURL in
            result = Result { try read(coordinatedURL) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }
    enum StorageKind {
        case externalDrive
        case networkShare
        case cloudStorage
    }

    struct StorageLocation {
        let name: String
        let url: URL
        let kind: StorageKind
        var isLocalArchive: Bool = false
        var isDisabled: Bool = false
        // Prepared by background discovery, never resolve mounted paths merely
        // to draw a location button (a disconnected SMB mount may wait in stat).
        var resolvedPreferencePath: String? = nil
        var externalProvider: String? = nil
        var syncProvider: String? = nil
        var smbShareURL: URL? = nil
        var preferencePath: String { resolvedPreferencePath ?? url.standardizedFileURL.path }
        var visibleByDefault: Bool { !isLocalArchive && !isDisabled }
        var syncManagementApplication: String? {
            guard kind == .cloudStorage, !isLocalArchive else { return nil }
            return ["drive": "Google Drive", "onedrive": "OneDrive", "dropbox": "Dropbox",
                    "iclouddrive": "iCloud Drive"][syncProvider ?? ""]
        }
        var previousDefaultNames: [String] {
            let component = url.lastPathComponent
            if component.hasPrefix("OneDrive-FreigegebeneBibliotheken") {
                return ["OneDrive — " + String(component.dropFirst("OneDrive-".count))]
            }
            return []
        }

        var displayName: String {
            if isLocalArchive { return "\(name) — \(L10n.get("cloud_local_archive"))" }
            if isDisabled { return "\(name) — \(L10n.get("location_disabled"))" }
            return name
        }
    }

    struct CloudMenuSelection {
        let name: String
        let provider: String
        let paths: [String]
    }

    // The locations are already discovered off the main thread. Building a
    // context menu must not read configuration or stat a mounted share.
    static func cloudMenuSelection(for urls: [URL], locations: [StorageLocation]) -> CloudMenuSelection? {
        guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return nil }
        let components = urls.map { DesktopLocationPreferences.mountPathComponents($0.path) }
        let roots = locations.map { ($0, DesktopLocationPreferences.mountPathComponents($0.url.path)) }
        func sameComponent(_ left: Substring, _ right: Substring) -> Bool {
            left.utf8.elementsEqual(right.utf8)
        }
        func enclosingRoot(_ path: ArraySlice<Substring>) -> (StorageLocation, ArraySlice<Substring>)? {
            roots.filter { path.starts(with: $0.1, by: sameComponent) }.max { $0.1.count < $1.1.count }
        }
        guard let (location, root) = enclosingRoot(components[0]), location.visibleByDefault,
              let provider = location.syncProvider ?? location.externalProvider,
              components.allSatisfy({ enclosingRoot($0)?.1.elementsEqual(root, by: sameComponent) == true }) else { return nil }
        return CloudMenuSelection(name: location.name, provider: provider, paths: components.map {
            "/" + $0.dropFirst(root.count).joined(separator: "/")
        })
    }

    // A listed child can be replaced after the menu is displayed, or a path
    // can reach the provider through a symlinked ancestor. Check only when
    // copying the path and keep all filesystem reads off the main thread.
    static func isUnaliasedCloudMenuEntry(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let path = url.path
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT != S_IFLNK,
              let resolved = realpath(path, nil) else { return false }
        defer { free(resolved) }
        let selected = DesktopLocationPreferences.mountPathComponents(path)
        let physical = DesktopLocationPreferences.mountPathComponents(String(cString: resolved))
        return selected.elementsEqual(physical) { $0.utf8.elementsEqual($1.utf8) }
    }

    static func disconnectedMounts(previous: [StorageLocation], current: [StorageLocation]) -> [StorageLocation] {
        let currentMounts = Set(current.filter { $0.kind != .cloudStorage }.map(\.preferencePath))
        return previous.filter { $0.kind != .cloudStorage && !currentMounts.contains($0.preferencePath) }
    }

    enum FullDiskAccessStatus: Equatable {
        case granted
        case denied
        case unavailable
    }

    static var homeDirectory: URL {
#if targetEnvironment(macCatalyst) || os(macOS)
        if let passwordEntry = getpwuid(getuid()),
           let home = passwordEntry.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: home), isDirectory: true)
        }
#endif
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var downloadsDirectory: URL {
        homeDirectory.appendingPathComponent("Downloads", isDirectory: true)
    }

    static var desktopDirectory: URL {
        homeDirectory.appendingPathComponent("Desktop", isDirectory: true)
    }

    /// Finds storage already made available by macOS.
    static func availableStorageLocations() -> [StorageLocation] {
#if targetEnvironment(macCatalyst)
        let mounts = mountedStorageLocations(in: URL(fileURLWithPath: "/Volumes", isDirectory: true),
                                             includeUserCloudMounts: true, includeUserMountedDisks: true)
        let mountedPaths = Set(mounts.map { $0.url.path })
        let result = mounts + cloudStorageLocations(in: homeDirectory).filter { !mountedPaths.contains($0.url.path) }

        let order: (StorageKind) -> Int = {
            switch $0 {
            case .externalDrive: return 0
            case .networkShare: return 1
            case .cloudStorage: return 2
            }
        }
        return result.sorted {
            let leftOrder = order($0.kind)
            let rightOrder = order($1.kind)
            if leftOrder != rightOrder { return leftOrder < rightOrder }
            if $0.isLocalArchive != $1.isLocalArchive { return !$0.isLocalArchive }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
#else
        return []
#endif
    }

#if targetEnvironment(macCatalyst) || os(macOS)
    /// Catalyst can omit mounted SMB shares from Foundation's volume list.
    /// Use the kernel's cached mount table without probing arbitrary /Volumes
    /// children or reading remote filesystem metadata to discover a mount.
    static func mountedStorageLocations(in directory: URL, includeUserCloudMounts: Bool = false,
                                        includeUserMountedDisks: Bool = false) -> [StorageLocation] {
        var mounts: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&mounts, MNT_NOWAIT)
        guard let mounts else { return [] }
        defer { free(mounts) }
        guard count > 0 else { return [] }
        return storageLocations(in: directory, mounts: UnsafeBufferPointer(start: mounts, count: Int(count)),
            includeUserCloudMounts: includeUserCloudMounts, includeUserMountedDisks: includeUserMountedDisks,
            resolveProviders: ExternalRclonePlaces.providers)
    }

    static func storageLocations(in directory: URL, mounts: UnsafeBufferPointer<statfs>,
                                 includeUserCloudMounts: Bool, includeUserMountedDisks: Bool,
                                 resolveProviders: (Set<Data>) -> [Data: String]) -> [StorageLocation] {
        let directoryPath = DesktopLocationPreferences.mountPath(directory.path)
        let prefix = directoryPath == "/" ? "/" : directoryPath + "/"
        var seen = Set<Data>()
        var rcloneCandidates = Set<Data>()
        var requiresRcloneProvider = Set<Data>()
        func mountString<T>(_ field: T) -> String? {
            var field = field
            return withUnsafeBytes(of: &field) { bytes in
                String(bytes: bytes.prefix { $0 != 0 }, encoding: .utf8)
            }
        }
        let locations: [StorageLocation] = mounts.compactMap { entry in
            guard let path = mountString(entry.f_mntonname), path.hasPrefix("/") else { return nil }
            // rclone can mount in a user-owned folder outside /Volumes.
            let owned = entry.f_owner == geteuid()
            let type = mountString(entry.f_fstypename) ?? ""
            let isLocal = entry.f_flags & UInt32(MNT_LOCAL) != 0
            let loopback = includeUserCloudMounts && owned && type == "nfs" &&
                mountString(entry.f_mntfromname).map { $0.hasPrefix("localhost:/") || $0.hasPrefix("127.0.0.1:/") || $0.hasPrefix("[::1]:/") } == true
            let userFUSE = owned && ["macfuse", "osxfuse", "fusefs", "fuse.rclone"].contains(type)
            // These filesystem modules can mount at a user-owned path.
            let userMountedDisk = includeUserMountedDisks && owned && isLocal &&
                ["ntfs", "openntfs", "openntfs2", "ext4"].contains(type)
            let managedWebDAV = includeUserMountedDisks && owned && type == "webdav" &&
                RemoteConnection.webDAVMountParent(path) != nil
            let includeOutsideDirectory = loopback || userMountedDisk || managedWebDAV || (includeUserCloudMounts && userFUSE)
            let normalized = DesktopLocationPreferences.mountPath(path)
            let key = Data(normalized.utf8)
            let insideDirectory = key.starts(with: prefix.utf8) && key.count > prefix.utf8.count
            guard includeOutsideDirectory || insideDirectory else { return nil }
            let url = URL.nativeFileURL(normalized, isDirectory: true)
            guard normalized != "/",
                  !url.lastPathComponent.hasPrefix("."), seen.insert(key).inserted else { return nil }
            if loopback || userFUSE {
                rcloneCandidates.insert(key)
            }
            if !insideDirectory && userFUSE { requiresRcloneProvider.insert(key) }
            let local = !loopback && isLocal && (!userFUSE || insideDirectory)
            let name = local ? (try? url.resourceValues(forKeys: [.volumeNameKey]).volumeName) : nil
            return StorageLocation(name: name ?? url.lastPathComponent, url: url,
                                   kind: local ? .externalDrive : .networkShare, resolvedPreferencePath: normalized,
                                   smbShareURL: type == "smbfs" ? mountString(entry.f_mntfromname).flatMap(RemoteConnection.smbMountSource) : nil)
        }
        let providers = resolveProviders(rcloneCandidates)
        return locations.compactMap { location in
            var location = location
            let key = Data(location.url.path.utf8)
            location.externalProvider = providers[key]
            guard !requiresRcloneProvider.contains(key) || location.externalProvider != nil else { return nil }
            return location
        }
    }
#endif

    /// Removal requires Google's preserved-domain marker on a real folder
    /// directly inside CloudStorage. A dated name alone is only a display hint.
    static func isRemovableGoogleDriveArchive(_ url: URL, in home: URL = homeDirectory) -> Bool {
        let root = home.appendingPathComponent("Library/CloudStorage", isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL
        let folder = url.standardizedFileURL
        guard url.isFileURL, folder.deletingLastPathComponent().path == root.path,
              folder.lastPathComponent.hasPrefix("GoogleDrive-") else { return false }
        var folderInfo = stat()
        var markerInfo = stat()
        let marker = folder.appendingPathComponent(".drive_fs_ignore_preserved_domain")
        return lstat(folder.path, &folderInfo) == 0 && (folderInfo.st_mode & S_IFMT) == S_IFDIR
            && lstat(marker.path, &markerInfo) == 0 && (markerInfo.st_mode & S_IFMT) == S_IFREG
    }

    /// Discover provider-published folders, not app bundles: an installed client
    /// without a signed-in/syncing account does not expose a filesystem to browse.
    /// Keep preserved Google domains accessible, but never present them as live accounts.
    static func cloudStorageLocations(in home: URL, providerDefaults: UserDefaults = .commander) -> [StorageLocation] {
        let fm = FileManager.default
        var result: [StorageLocation] = []
        var addedPaths = Set<String>()
        func append(_ url: URL, name: String, provider: String? = nil) {
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            guard isDirectory(resolved), addedPaths.insert(resolved.path).inserted else { return }
            let archived = isPreservedCloudDirectory(resolved)
            let disabled = !archived && knownProviderDisabled(resolved, defaults: providerDefaults)
            result.append(StorageLocation(name: name, url: resolved, kind: .cloudStorage,
                isLocalArchive: archived, isDisabled: disabled, syncProvider: provider))
        }

        let cloudRoot = home.appendingPathComponent("Library/CloudStorage", isDirectory: true)
        let cloudProviders = (try? fm.contentsOfDirectory(
            at: cloudRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        for provider in cloudProviders {
            let values = try? provider.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true || values?.isSymbolicLink == true else { continue }
            let name = provider.lastPathComponent
            append(provider, name: cloudDisplayName(name), provider: syncProvider(for: name))
        }

        let iCloudDrive = home.appendingPathComponent(
            "Library/Mobile Documents/com~apple~CloudDocs",
            isDirectory: true
        )
        append(iCloudDrive, name: "iCloud Drive", provider: "iclouddrive")
        // Dropbox's sync folder may have been moved outside the home directory.
        if let data = try? Data(contentsOf: home.appendingPathComponent(".dropbox/info.json")),
           let accounts = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] {
            for account in accounts.values {
                if let path = account["path"] as? String, path.hasPrefix("/") {
                    append(URL(fileURLWithPath: path, isDirectory: true), name: "Dropbox", provider: "dropbox")
                }
            }
        }

        // Older sync clients and user-visible links can live in the home folder.
        // Resolve links before deduplication; never recursively search private app data.
        let homeChildren = (try? fm.contentsOfDirectory(at: home,
            includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        for folder in homeChildren {
            let name = folder.lastPathComponent
            if ["OneDrive", "Dropbox", "Google Drive", "Box"].contains(name) ||
                name.hasPrefix("OneDrive - ") || name.hasPrefix("OneDrive-") || name.hasPrefix("GoogleDrive-") {
                append(folder, name: cloudDisplayName(name), provider: syncProvider(for: name))
            }
        }
        return result.sorted {
            if $0.isLocalArchive != $1.isLocalArchive { return !$0.isLocalArchive }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private static func syncProvider(for directoryName: String) -> String? {
        if directoryName == "Google Drive" || directoryName.hasPrefix("GoogleDrive-") { return "drive" }
        if directoryName == "OneDrive" || directoryName.hasPrefix("OneDrive-") || directoryName.hasPrefix("OneDrive - ") {
            return "onedrive"
        }
        if directoryName == "Dropbox" || directoryName.hasPrefix("Dropbox-") { return "dropbox" }
        return nil
    }

    private static func isPreservedCloudDirectory(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        let datedGoogleCopy = name.hasPrefix("GoogleDrive-") &&
            name.range(of: #" \(\d{2}\.\d{2}\.\d{2} \d{2}:\d{2}\)$"#, options: .regularExpression) != nil
        return datedGoogleCopy || FileManager.default.fileExists(atPath: url.appendingPathComponent(".drive_fs_ignore_preserved_domain").path)
    }

    static func isDirectory(_ url: URL) -> Bool {
        // File Provider placeholders expose their type as URL metadata even when
        // no content is downloaded. Fall back to stat for ordinary symlinks.
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { return true }
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    static func isCloudStorage(_ url: URL, home: URL = homeDirectory) -> Bool {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let roots = ["Library/CloudStorage", "Library/Mobile Documents"].map {
            home.appendingPathComponent($0).resolvingSymlinksInPath().standardizedFileURL.path
        }
        if roots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return true }
        let homePath = home.resolvingSymlinksInPath().standardizedFileURL.path
        return isCloudHomeFolder(path, homePath: homePath)
    }

    static func needsOnlineTrash(_ url: URL) -> Bool {
        var parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let path = parent.appendingPathComponent(url.lastPathComponent).path
        let synced = isCloudStoragePath(path, homePath: homeDirectory.resolvingSymlinksInPath().standardizedFileURL.path)
        if webDAVTrashPolicy(at: path) == .provider { return true }
        if synced && isRemovableGoogleDriveArchive(url.standardizedFileURL) { return false }
        while parent.path != "/" {
            if synced && isRemovableGoogleDriveArchive(parent) { return false }
            parent.deleteLastPathComponent()
        }
        return synced
    }

    struct SyncedCloudTrashTarget: Equatable, Sendable {
        let url: URL
        let domainRoot: URL
        let provider: String
    }

    /// Resolve aliases above the source, leaving the selected entry untouched.
    /// The native bridge must independently verify the File Provider domain.
    static func syncedCloudTrashTarget(_ url: URL, home: URL = homeDirectory) -> SyncedCloudTrashTarget? {
        guard url.isFileURL else { return nil }
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let name = url.lastPathComponent
        guard CloudConnection.validName(name) else { return nil }
        let target = parent.appendingNativePath(name)
        let iCloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL
        if parent.pathComponents.starts(with: iCloud.pathComponents) {
            if parent.path == iCloud.path && ["desktop", "documents"].contains(name.lowercased()) { return nil }
            return SyncedCloudTrashTarget(url: target, domainRoot: iCloud, provider: "iclouddrive")
        }

        let root = home.appendingPathComponent("Library/CloudStorage", isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL
        let rootComponents = root.pathComponents
        let parentComponents = parent.pathComponents
        guard parentComponents.count > rootComponents.count,
              parentComponents.starts(with: rootComponents) else { return nil }
        let domainName = parentComponents[rootComponents.count]
        let domainRoot = root.appendingPathComponent(domainName, isDirectory: true)
        guard let provider = syncProvider(for: domainName), !isPreservedCloudDirectory(domainRoot) else { return nil }
        // Google Drive and OneDrive shared-library domains expose virtual
        // top-level folders outside the user's ordinary document hierarchy.
        let sharedLibrary = domainName.lowercased().hasPrefix("onedrive-sharedlibraries") ||
            domainName.lowercased().hasPrefix("onedrive-freigegebenebibliotheken")
        if (provider == "drive" || sharedLibrary) && parentComponents.count == rootComponents.count + 1 { return nil }
        return SyncedCloudTrashTarget(url: target, domainRoot: domainRoot, provider: provider)
    }

    static func usesPrivateWebDAVTrash(_ url: URL) -> Bool {
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        return webDAVTrashPolicy(at: parent.appendingPathComponent(url.lastPathComponent).path) == .recovery
    }

#if targetEnvironment(macCatalyst)
    /// For verified OneDrive and Dropbox domains, a coordinated delete reaches
    /// the provider's recovery area even when Foundation's trash API rejects
    /// the item. Check for local changes that have not reached the server first.
    static func trashUploadedProviderItem(_ source: URL,
                                          expectedIdentity: DurableTransferQueue.DeletionIdentity) throws {
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isUbiquitousItemKey,
            .ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey, .ubiquitousItemUploadingErrorKey]
        func requireUploaded(_ url: URL) throws {
            let fresh = URL(fileURLWithPath: url.path)
            let status = try fresh.resourceValues(forKeys: keys)
            guard status.isSymbolicLink == false, status.isUbiquitousItem == true,
                  status.ubiquitousItemIsUploaded == true, status.ubiquitousItemIsUploading == false,
                  status.ubiquitousItemUploadingError == nil else {
                throw CocoaError(.fileWriteNoPermission, userInfo: [NSURLErrorKey: fresh])
            }
        }

        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: source, options: .forDeleting,
                                       error: &coordinationError) { url in
            result = Result {
                try requireUploaded(url)
                let files = FileManager.default
                if expectedIdentity.kind == UInt32(S_IFDIR) {
                    var enumerationError: Error?
                    guard let children = files.enumerator(at: url, includingPropertiesForKeys: Array(keys),
                                                          errorHandler: { _, error in
                        enumerationError = error
                        return false
                    }) else { throw CocoaError(.fileReadUnknown, userInfo: [NSURLErrorKey: url]) }
                    for case let child as URL in children { try requireUploaded(child) }
                    if let enumerationError { throw enumerationError }
                }
                guard try DurableTransferQueue.DeletionIdentity.read(url) == expectedIdentity else {
                    throw DurableFileCopy.Failure.changedSource
                }
                try files.removeItem(at: url)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: source]) }
        try result.get()
    }
#endif

    /// The online API cannot identify aliases exported as local paths. Claim
    /// pCloud WebDAV and possibly cloud-backed mounts while trash is in flight.
    static func pCloudTrashMounts() -> [URL]? {
        var mounts: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&mounts, MNT_NOWAIT)
        guard let mounts else { return nil }
        defer { free(mounts) }
        guard count > 0 else { return nil }
        func string<T>(_ field: T) -> String {
            withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        let candidates: [URL] = UnsafeBufferPointer(start: mounts, count: Int(count)).compactMap { entry in
            let type = string(entry.f_fstypename)
            let source = string(entry.f_mntfromname)
            if type == "webdav" {
                guard RemoteConnection.webDAVMountRequiresProviderTrash(source) else { return nil }
            } else {
                let loopbackNFS = type == "nfs" &&
                    ["localhost:/", "127.0.0.1:/", "[::1]:/"].contains { source.hasPrefix($0) }
                guard loopbackNFS || type.contains("fuse") || type.hasPrefix("pcloud") else { return nil }
            }
            let path = string(entry.f_mntonname)
            guard path.hasPrefix("/"), path != "/" else { return nil }
            return URL.nativeFileURL(path, isDirectory: true)
        }
        return candidates + ["Library/CloudStorage", "pCloud Drive"].map {
            homeDirectory.appendingPathComponent($0, isDirectory: true)
        }
    }

    private enum WebDAVTrashPolicy { case recovery, provider }

    private static func webDAVTrashPolicy(at path: String) -> WebDAVTrashPolicy? {
        let path = DesktopLocationPreferences.mountPath(path)
        var mounts: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&mounts, MNT_NOWAIT)
        if let mounts {
            defer { free(mounts) }
            func string<T>(_ field: T) -> String {
                withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            }
            var nearest: (length: Int, type: String, source: String)?
            for entry in UnsafeBufferPointer(start: mounts, count: max(0, Int(count))) {
                let root = DesktopLocationPreferences.mountPath(string(entry.f_mntonname))
                guard root != "/", (path.utf8.elementsEqual(root.utf8) || path.utf8.starts(with: (root + "/").utf8)),
                      root.utf8.count > (nearest?.length ?? 0) else { continue }
                nearest = (root.utf8.count, string(entry.f_fstypename), string(entry.f_mntfromname))
            }
            if let nearest {
                guard nearest.type == "webdav" else { return nil }
                return RemoteConnection.webDAVMountRequiresProviderTrash(nearest.source) ? .provider : .recovery
            }
        }
        let parts = path.split(separator: "/")
        return RemoteConnection.webDAVMountParent("/" + parts.prefix(3).joined(separator: "/")) != nil ? .provider : nil
    }

    private static func isCloudStoragePath(_ path: String, homePath: String) -> Bool {
        for folder in ["Library/CloudStorage", "Library/Mobile Documents"] {
            let root = homePath + "/" + folder
            if path == root || path.hasPrefix(root + "/") { return true }
        }
        return isCloudHomeFolder(path, homePath: homePath)
    }

    private static func isCloudHomeFolder(_ path: String, homePath: String) -> Bool {
        let homePath = homePath + "/"
        guard path.hasPrefix(homePath), let first = path.dropFirst(homePath.count).split(separator: "/").first else { return false }
        return ["OneDrive", "Dropbox", "Google Drive", "Box"].contains(String(first)) ||
            first.hasPrefix("OneDrive - ") || first.hasPrefix("OneDrive-") || first.hasPrefix("GoogleDrive-")
    }

    static func directoryContents(at url: URL, showHidden: Bool) throws -> [URL] {
        let read: (URL) throws -> [URL] = { directory in
            let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
            let options: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
            let files = FileManager.default
            do {
                return try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: options)
            } catch {
                // Foundation's URL enumerator can reject a valid symlink at
                // the last component. Preserve the chosen path for navigation.
                guard (try? directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true else { throw error }
                let target = directory.resolvingSymlinksInPath()
                guard target != directory else { throw error }
                return try files.contentsOfDirectory(at: target, includingPropertiesForKeys: keys, options: options).map { child in
                    directory.appendingPathComponent(child.lastPathComponent, isDirectory: child.hasDirectoryPath)
                }
            }
        }
#if targetEnvironment(macCatalyst) || os(macOS)
        if isCloudStorage(url) {
            // Run off the UI thread. Coordinate the directory listing with its
            // provider; do not read file contents or recursively hydrate the drive.
            var coordinationError: NSError?
            var result: Result<[URL], Error>?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges, .immediatelyAvailableMetadataOnly],
                error: &coordinationError) { coordinatedURL in
                    result = Result { try read(coordinatedURL) }
                }
            if let coordinationError {
                noteProviderAccess(url, error: coordinationError as NSError)
                throw coordinationError
            }
            guard let result else { throw CocoaError(.fileReadUnknown) }
            do {
                let contents = try result.get()
                noteProviderAccess(url, error: nil)
                return contents
            } catch {
                noteProviderAccess(url, error: error as NSError)
                throw error
            }
        }
        return try read(url)
#else
        return try coordinatedRead(at: url, read)
#endif
    }

    static func cloudClientName(for url: URL) -> String? {
        // The listing timeout calls this on the main thread. Standardizing a
        // file URL can probe reachability and block on the same offline mount.
        let components = DesktopLocationPreferences.lexicalPathComponents(url.path)
        for (prefix, name) in [("OneDrive", "OneDrive"), ("GoogleDrive", "Google Drive"),
                               ("Dropbox", "Dropbox"), ("Box-", "Box")] {
            if components.contains(where: { $0.hasPrefix(prefix) }) { return name }
        }
        return nil
    }

    static func isDisabledProvider(_ error: NSError) -> Bool {
        // NSFileProviderErrorDomainDisabled: the OS reports a user-disabled domain.
        if error.domain == "NSFileProviderErrorDomain" && error.code == -2011 { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError { return isDisabledProvider(underlying) }
        return false
    }

    private static func cloudDisplayName(_ directoryName: String) -> String {
        let knownPrefixes: [(String, String)] = [
            ("GoogleDrive-", "Google Drive — "),
            ("OneDrive-", "OneDrive — "),
            ("Dropbox-", "Dropbox — "),
            ("Box-", "Box — ")
        ]
        for (prefix, replacement) in knownPrefixes where directoryName.hasPrefix(prefix) {
            let account = String(directoryName.dropFirst(prefix.count))
            if prefix == "OneDrive-", account.hasPrefix("FreigegebeneBibliotheken") {
                return L10n.get("onedrive_shared_local")
            }
            return replacement + account
        }
        return directoryName
    }

    /// macOS has no public API that returns the Full Disk Access switch. Reading one of
    /// the user's TCC-protected Library folders is the established fail-closed probe.
    /// The probe never creates, changes, or uploads a file.
    static func fullDiskAccessStatus() -> FullDiskAccessStatus {
#if targetEnvironment(macCatalyst)
        let protectedDirectories = ["Mail", "Safari", "Messages"].map {
            homeDirectory.appendingPathComponent("Library/\($0)", isDirectory: true)
        }
        var sawPermissionDenial = false
        for directory in protectedDirectories {
            do {
                _ = try FileManager.default.contentsOfDirectory(
                    at: directory,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                )
                return .granted
            } catch {
                let nsError = error as NSError
                let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
                if nsError.code == NSFileReadNoPermissionError ||
                    (underlying?.domain == NSPOSIXErrorDomain &&
                     (underlying?.code == Int(EACCES) || underlying?.code == Int(EPERM))) {
                    sawPermissionDenial = true
                }
            }
        }
        return sawPermissionDenial ? .denied : .unavailable
#else
        return .unavailable
#endif
    }
}

#if targetEnvironment(macCatalyst) || os(macOS)
/// Observe only the folder the user is browsing, not an entire cloud account.
/// Its owner must stop registration explicitly: NSFileCoordinator retains presenters.
final class CloudDirectoryObserver: NSObject, NSFilePresenter {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        return queue
    }()
    private let onChange: () -> Void

    init(url: URL, onChange: @escaping () -> Void) {
        presentedItemURL = url
        self.onChange = onChange
        super.init()
        NSFileCoordinator.addFilePresenter(self)
    }

    func stop() { NSFileCoordinator.removeFilePresenter(self) }
    func presentedItemDidChange() { onChange() }
    func presentedSubitemDidAppear(at url: URL) { onChange() }
    func presentedSubitemDidChange(at url: URL) { onChange() }
    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { onChange() }
    func presentedItemDidMove(to newURL: URL) { onChange() }
    func accommodatePresentedSubitemDeletion(at url: URL, completionHandler: @escaping (Error?) -> Void) {
        completionHandler(nil)
        onChange()
    }
}
#endif
