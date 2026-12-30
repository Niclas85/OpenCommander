import Foundation
import UniformTypeIdentifiers
import Darwin

#if targetEnvironment(macCatalyst)
extension FileDropDestination {
    /// Publish only into the captured directory and only under a free name.
    /// Cross-volume and unsupported renames need a separately staged copy.
    func moveFromSameVolume(_ source: URL, to destination: URL) throws -> Bool {
        guard destination.deletingLastPathComponent().standardizedFileURL.path == url.standardizedFileURL.path,
              isCurrent else { throw CommanderArchiveFailure.destinationChanged }
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else {
            guard isCurrent else { throw CommanderArchiveFailure.destinationChanged }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(descriptor) }
        var held = stat()
        guard fstat(descriptor, &held) == 0, matches(held), isCurrent else { throw CommanderArchiveFailure.destinationChanged }
        let name = destination.lastPathComponent
        guard renameatx_np(AT_FDCWD, source.path, descriptor, name, UInt32(RENAME_EXCL)) == 0 else {
            let failure = errno
            if [EXDEV, ENOTSUP, EOPNOTSUPP, EINVAL].contains(failure) { return false }
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
        guard isCurrent else {
            _ = renameatx_np(descriptor, name, AT_FDCWD, source.path, UInt32(RENAME_EXCL))
            throw CommanderArchiveFailure.destinationChanged
        }
        return true
    }
}
#endif

/// A single decision for the cursor and the committed transfer. Modifier bits
/// are deliberately independent of AppKit so this policy is testable on its own.
enum FileDropAction: Equatable {
    case copy, move, forbidden

    static func useOpenDirectory(internalDrag: Bool, samePane: Bool, modifiers: Int) -> Bool {
        internalDrag && !samePane && modifiers & 4 == 0
    }
    // UIKit's copy-only cross-process transport is distinct from the user's
    // explicit file operation. Moving still requires a verified original URL.
    static func externalMove(modifiers: Int, moveMode: Bool) -> Bool {
        modifiers & 1 == 0 && (modifiers & 2 != 0 || moveMode)
    }
    static func resolve(modifiers: Int, moveMode: Bool, allowsMove: Bool, archive: Bool) -> Self {
        let option = modifiers & 1 != 0, command = modifiers & 2 != 0
        // Command-Option requests a link, not a destructive move.
        if option && command { return .forbidden }
        if archive || option { return .copy }
        if command { return allowsMove ? .move : .forbidden }
        return moveMode && allowsMove ? .move : .copy
    }
}

#if canImport(UIKit)
import UIKit

#if targetEnvironment(macCatalyst)
@MainActor enum CommanderPaneDrop {
    static func targetsOpenDirectory(_ session: UIDropSession, destination: AnyObject) -> Bool {
        let context = session.localDragSession?.localContext
        let local = context as? CommanderPane
        let cloud = (context as? OneDriveBrowser) ?? session.items.first.flatMap { OneDriveSelection.resolve($0)?.browser }
        return FileDropAction.useOpenDirectory(internalDrag: local != nil || cloud != nil,
            samePane: local === destination || cloud === destination,
            modifiers: DesktopBridge.shared?.dragModifierKeys() ?? 0)
    }
}

@MainActor enum CommanderDragPreview {
    static func make(name: String, folder: Bool) -> UIDragPreview {
        let label = UILabel()
        label.text = name
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .label
        label.lineBreakMode = .byTruncatingMiddle

        let width = min(240, max(84, ceil(label.intrinsicContentSize.width) + 42))
        let card = UIView(frame: CGRect(x: 0, y: 0, width: width, height: 34))
        card.backgroundColor = .secondarySystemBackground
        card.layer.cornerRadius = 6
        card.layer.borderWidth = 1
        card.layer.borderColor = UIColor.separator.cgColor

        let icon = UIImageView(image: UIImage(systemName: folder ? "folder.fill" : "doc.fill"))
        icon.frame = CGRect(x: 9, y: 8, width: 18, height: 18)
        icon.contentMode = .scaleAspectFit
        icon.tintColor = folder ? .systemOrange : .systemBlue
        label.frame = CGRect(x: 33, y: 0, width: width - 42, height: 34)
        card.addSubview(icon)
        card.addSubview(label)

        let parameters = UIDragPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(roundedRect: card.bounds, cornerRadius: 6)
        CommanderDragDiagnostics.event("named drag preview supplied")
        return UIDragPreview(view: card, parameters: parameters)
    }
}
#endif

/// Outline the directory being offered, even when its file list is empty.
@MainActor final class CommanderDropIndicator {
    private let outline = UIView()

    init() {
        outline.isUserInteractionEnabled = false
        outline.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.10)
        outline.layer.borderWidth = 2
        outline.layer.cornerRadius = 4
    }

    func show(in table: UITableView, row: IndexPath?) {
        let target = row.map { table.rectForRow(at: $0) } ?? table.bounds
        let visible = target.intersection(table.bounds)
        guard visible.width > 4, visible.height > 4 else { clear(); return }
        outline.frame = visible.insetBy(dx: 2, dy: 2)
        outline.layer.borderColor = UIColor.systemBlue.resolvedColor(with: table.traitCollection).cgColor
        if outline.superview !== table {
            table.addSubview(outline)
            CommanderDragDiagnostics.event("drop outline shown")
        }
        table.bringSubviewToFront(outline)
    }

    func clear() {
        guard outline.superview != nil else { return }
        outline.removeFromSuperview()
        CommanderDragDiagnostics.event("drop outline cleared")
    }
}

extension FileDropTransfer {
    static func location(_ session: UIDropSession, in view: UIView) -> CGPoint {
        guard let window = view.window else { return session.location(in: view) }
        // Use one window coordinate space for both native and UIKit drops.
        return view.convert(session.location(in: window), from: window)
    }
}
extension FileDropAction {
    static func externalMove(moveMode: Bool) -> Bool {
        var modifiers = 0
#if targetEnvironment(macCatalyst)
        modifiers = DesktopBridge.shared?.dragModifierKeys() ?? 0
#endif
        return externalMove(modifiers: modifiers, moveMode: moveMode)
    }
    static func proposal(moveMode: Bool, allowsMove: Bool, archive: Bool) -> UIDropOperation {
        var modifiers = 0
#if targetEnvironment(macCatalyst)
        modifiers = DesktopBridge.shared?.dragModifierKeys() ?? 0
#endif
        switch resolve(modifiers: modifiers, moveMode: moveMode, allowsMove: allowsMove, archive: archive) {
        case .copy: return .copy
        case .move: return .move
        case .forbidden: return .forbidden
        }
    }
}
#endif

/// Owns provider files and security scopes until the transfer (including any
/// conflict dialog) finishes. Never delete a provider's original on cleanup.
final class FileDropBatch: @unchecked Sendable {
    struct Item {
        let url: URL
        let originalIdentity: SelectedFileIdentity?

        var isOriginal: Bool { originalIdentity != nil }
        var isCurrent: Bool { originalIdentity?.matches(url) ?? true }
    }
    // Foundation calls providers on arbitrary queues. Protect all mutable
    // state; consumers receive snapshots only after loading has completed.
    private let lock = NSLock()
    private var storedItems: [Item] = []
    private var originalPaths = Set<String>()
    var items: [Item] { lock.lock(); defer { lock.unlock() }; return storedItems }
    private var scopes: [URL] = []
    private var storedStagingDirectory: URL?
    private var released = false
    var stagingDirectory: URL? { lock.lock(); defer { lock.unlock() }; return storedStagingDirectory }

    func retainOriginal(_ url: URL) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !released else { throw CocoaError(.userCancelled) }
        guard url.isFileURL else { throw FileDropTransfer.Failure.unsupportedRepresentation }
        let scoped = url.startAccessingSecurityScopedResource()
        var entry = stat()
        guard lstat(url.path, &entry) == 0 else {
            let code = errno
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        // Resolve directory aliases while preserving the selected leaf. A
        // symbolic link is a separate entry, even when its target is missing.
        let path = url.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(url.lastPathComponent).standardizedFileURL.path
        if originalPaths.insert(path).inserted {
            if scoped { scopes.append(url) }
            storedItems.append(Item(url: url, originalIdentity: SelectedFileIdentity(entry)))
        } else if scoped {
            url.stopAccessingSecurityScopedResource()
        }
    }

    func retainTemporary(_ url: URL, suggestedName: String?) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !released else { throw CocoaError(.userCancelled) }
        guard url.isFileURL else { throw FileDropTransfer.Failure.unsupportedRepresentation }
        let fm = FileManager.default
        if storedStagingDirectory == nil {
            let root = fm.temporaryDirectory.appendingPathComponent("OpenCommanderDrop-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: root, withIntermediateDirectories: false)
            storedStagingDirectory = root
        }
        // Separate subdirectories preserve names of identically named drops.
        let container = storedStagingDirectory!.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: container, withIntermediateDirectories: false)
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        var entry = stat()
        let directory = lstat(url.path, &entry) == 0 && entry.st_mode & S_IFMT == S_IFDIR
        let suggested = suggestedName ?? url.lastPathComponent
        let safe = FileDropTransfer.safeName(suggested, fallback: url.lastPathComponent, directory: directory)
        let destination = container.appendingPathComponent(safe)
        // Must finish inside the provider callback: temporary URLs can vanish
        // as soon as that callback returns. Copy, never move the provider file.
        try fm.copyItem(at: url, to: destination)
        storedItems.append(Item(url: destination, originalIdentity: nil))
    }

    func releaseResources() {
        lock.lock()
        defer { lock.unlock() }
        guard !released else { return }
        released = true
        for url in scopes { url.stopAccessingSecurityScopedResource() }
        scopes.removeAll()
        if let storedStagingDirectory { try? FileManager.default.removeItem(at: storedStagingDirectory) }
    }

    deinit { releaseResources() }
}

enum FileDropTransfer {
    /// Location reordering is UI state, never file or plain-text content.
    static let locationReorderType = "com.github.niklaus85.opencommander.location-reorder"
    private final class CompletionState: @unchecked Sendable {
        private let lock = NSLock()
        private var completed = false
        private var timedOut = false
        private var activeLoad: UUID?
        private var progress: Progress?
        var isCompleted: Bool { lock.lock(); defer { lock.unlock() }; return completed }
        func beginLoad() -> UUID? {
            lock.lock(); defer { lock.unlock() }
            guard !completed else { return nil }
            let id = UUID()
            activeLoad = id; progress = nil
            return id
        }
        func track(_ value: Progress, for id: UUID) {
            lock.lock()
            let cancel = timedOut
            if !completed, activeLoad == id { progress = value }
            lock.unlock()
            if cancel { DispatchQueue.global(qos: .utility).async { value.cancel() } }
        }
        func finishOnce(timedOut: Bool) -> Bool {
            lock.lock()
            guard !completed else { lock.unlock(); return false }
            completed = true
            self.timedOut = timedOut
            let pending = progress
            progress = nil; activeLoad = nil
            lock.unlock()
            if timedOut, let pending { DispatchQueue.global(qos: .utility).async { pending.cancel() } }
            return true
        }
    }
    static func error(_ message: String) -> NSError {
        NSError(domain: "OpenCommander.FileDrop", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func safeName(_ name: String, fallback: String, directory: Bool = false) -> String {
        // Safari and other NSItemProvider clients can supply only a private
        // hidden transport filename. Publishing that name makes a successful
        // drop disappear from the ordinary file list. Never rename originals;
        // this policy is used only for our retained temporary representation.
        func transportName(_ value: String) -> Bool {
            // Foundation can sanitize a suggested leading dot into an
            // underscore before delivering the file representation.
            guard value.first == "." || value.first == "_" else { return false }
            let name = value.dropFirst()
            return name.hasPrefix("com.apple.Foundation.NSItemProvider.") || name.hasPrefix("NSItemProvider.")
        }
        let fallbackLeaf = (fallback as NSString).lastPathComponent
        let ext = (fallbackLeaf as NSString).pathExtension
        let generic = directory ? "Dropped Folder" :
            "Dropped File" + (!ext.isEmpty && ext.count <= 16 && ext.unicodeScalars.allSatisfy(CharacterSet.alphanumerics.contains) ? "." + ext : "")
        func validLeaf(_ value: String, trimmed: String) -> Bool {
            !trimmed.isEmpty && trimmed != "." && trimmed != ".." && !value.contains("/") &&
                !value.contains("\\") && !value.contains("\0") && !transportName(trimmed)
        }
        let fallback = validLeaf(fallbackLeaf, trimmed: fallbackLeaf.trimmingCharacters(in: .whitespacesAndNewlines)) ? fallbackLeaf : generic
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validLeaf(name, trimmed: trimmed) else { return fallback }
        // File names can contain intentional edge whitespace. Extension
        // inference is for plain suggested names, such as browser image titles.
        if !directory, name == trimmed, (name as NSString).pathExtension.isEmpty,
           !(fallback as NSString).pathExtension.isEmpty {
            return name + "." + (fallback as NSString).pathExtension
        }
        return name
    }

    private static func fileTypes(_ provider: NSItemProvider) -> [String] {
        var seen = Set<String>()
        return provider.registeredTypeIdentifiers.filter { identifier in
            guard identifier != locationReorderType, let type = UTType(identifier), !type.conforms(to: .url) else { return false }
            return (type.conforms(to: .content) || type.conforms(to: .data) || type.conforms(to: .directory)) && seen.insert(identifier).inserted
        }
    }

    static func canLoad(_ provider: NSItemProvider) -> Bool {
        provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) || !fileTypes(provider).isEmpty
    }

    static func provider(for url: URL) -> NSItemProvider {
        let provider = NSItemProvider(object: url as NSURL)
        provider.suggestedName = url.lastPathComponent
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentTypeKey])
        let detected = values?.contentType ?? .data
        // Some extensionless/dynamic files report public.item: that abstract
        // root is not a file-content representation. Export bytes as data.
        let type = values?.isDirectory == true ? UTType.folder :
            ((detected.conforms(to: .data) || detected.conforms(to: .content)) ? detected : .data)
        provider.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { completion in
            completion(Data(url.absoluteString.utf8), nil); return nil
        }
        provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: .openInPlace,
                                            visibility: .all) { completion in
            completion(url, false, nil)
            return nil
        }
        return provider
    }

    private final class VirtualProvider: NSItemProvider {
        var produce: ((@escaping (URL?, Bool, Error?) -> Void) -> Progress)?
    }

    /// Read-only virtual files never advertise an original file URL. Produce
    /// bytes on a worker queue and keep the private staging alive through the
    /// receiver callback; cancellation/failure removes only our own directory.
    static func materializingProvider(name: String, type: UTType,
        materialize: @escaping (URL, Progress) throws -> URL) -> NSItemProvider {
        let provider = VirtualProvider()
        provider.suggestedName = name
        let produce: (@escaping (URL?, Bool, Error?) -> Void) -> Progress = { completion in
            let progress = Progress(totalUnitCount: 1)
            DispatchQueue.global(qos: .userInitiated).async {
                let root = FileManager.default.temporaryDirectory.appendingPathComponent("OpenCommanderVirtualDrop-" + UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: root) }
                do {
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                    if progress.isCancelled { throw CocoaError(.userCancelled) }
                    let file = try materialize(root, progress)
                    guard file.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/") else { throw CocoaError(.fileReadNoPermission) }
                    if progress.isCancelled { throw CocoaError(.userCancelled) }
                    progress.completedUnitCount = 1
                    completion(file, false, nil)
                } catch { completion(nil, false, error) }
            }
            return progress
        }
        provider.produce = produce
        provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all, loadHandler: produce)
        return provider
    }

    /// Load in source order, fail the whole preparation if any item fails.
    /// No destination mutation or deletion occurs during provider loading.
    enum Failure: String, Error {
        case sourceChanged = "remote_changed"
        case destinationChanged = "drop_destination_changed"
        case timedOut = "drop_load_timeout"
        case unsupportedRepresentation = "drop_representation_unavailable"
    }

    static func load(_ providers: [NSItemProvider], timeout: TimeInterval = 120,
                     destination: FileDropDestination? = nil,
                     completion: @escaping (Result<FileDropBatch, Error>) -> Void) {
        let batch = FileDropBatch()
        let state = CompletionState()
        func finish(_ result: Result<FileDropBatch, Error>, timedOut: Bool = false) {
            guard state.finishOnce(timedOut: timedOut) else { return }
            if case .failure = result {
                if timedOut { DispatchQueue.global(qos: .utility).async { batch.releaseResources() } }
                else { batch.releaseResources() }
            }
            DispatchQueue.main.async { completion(result) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            finish(.failure(Failure.timedOut), timedOut: true)
        }
        func next(_ index: Int) {
            guard !state.isCompleted else { return }
            guard index < providers.count else {
                DispatchQueue.global(qos: .userInitiated).async {
                    guard !state.isCompleted else { return }
                    guard destination?.isCurrent != false else {
                        finish(.failure(Failure.destinationChanged))
                        return
                    }
                    let items = batch.items
                    guard items.allSatisfy(\.isCurrent) else {
                        finish(.failure(Failure.sourceChanged))
                        return
                    }
                    finish(items.isEmpty ? .failure(Failure.unsupportedRepresentation) : .success(batch))
                }
                return
            }
            let provider = providers[index]
            let types = fileTypes(provider)
            func representation(_ candidate: Int = 0, after lastFailure: Error? = nil) {
                guard candidate < types.count else {
                    finish(.failure(lastFailure ?? Failure.unsupportedRepresentation))
                    return
                }
                let received: (URL?, Bool, Error?) -> Void = { url, inPlace, failure in
                    guard !state.isCompleted else { return }
                    guard let url else {
                        representation(candidate + 1, after: failure ?? lastFailure)
                        return
                    }
                    do {
                        if inPlace { try batch.retainOriginal(url) }
                        else { try batch.retainTemporary(url, suggestedName: provider.suggestedName) }
                        // The next provider may complete on another queue; only
                        // one callback touches the batch at a time.
                        next(index + 1)
                    } catch {
                        // The callback may contain a URL that already expired
                        // or cannot be opened. A separately offered export may
                        // still be readable, without authority to move this URL.
                        if provider is VirtualProvider { finish(.failure(error)) }
                        else { representation(candidate + 1, after: error) }
                    }
                }
                // Catalyst serializes folder representations as ZIP files.
                // In-process exports retain their original producer so folder
                // payloads reach our staging as directories, never ZIP bytes.
                guard let id = state.beginLoad() else { return }
                let progress: Progress
                if let virtual = provider as? VirtualProvider, let produce = virtual.produce { progress = produce(received) }
                else { progress = provider.loadInPlaceFileRepresentation(forTypeIdentifier: types[candidate], completionHandler: received) }
                state.track(progress, for: id)
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                let hasFallback = !types.isEmpty
                guard let id = state.beginLoad() else { return }
                let progress = provider.loadObject(ofClass: NSURL.self) { object, failure in
                    guard !state.isCompleted else { return }
                    if let url = object as? URL, url.isFileURL {
                        do { try batch.retainOriginal(url); next(index + 1) }
                        catch {
                            // The URL can describe an original the receiving
                            // process cannot open. A separate file promise is
                            // still valid as a copy, with no move authority.
                            if hasFallback { representation(after: error) }
                            else { finish(.failure(error)) }
                        }
                    } else if hasFallback {
                        representation()
                    } else {
                        finish(.failure(failure ?? Failure.unsupportedRepresentation))
                    }
                }
                state.track(progress, for: id)
            } else { representation() }
        }
        DispatchQueue.global(qos: .userInitiated).async { next(0) }
    }
}
