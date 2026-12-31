import AppKit
import Carbon.HIToolbox
import IOKit
import UniformTypeIdentifiers
import Darwin
import QuickLookUI
import NetFS
import FileProvider

/// Raw SSH diagnostics stay private and bounded; only a stable error key leaves
/// the transport. Continue draining after the cap so a banner cannot block SSH.
private final class RemoteDiagnosticBuffer {
    private let lock = NSLock()
    private var bytes = Data()
    func append(_ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        bytes.append(chunk.prefix(max(0, 8192 - bytes.count)))
    }
    var data: Data { lock.lock(); defer { lock.unlock() }; return bytes }
}

/// Original file URLs use AppKit's cross-application move negotiation; UIKit
/// only accepts copy transport. Ordinary clicks continue through to Catalyst.
private final class NativeFileDropView: NSView {
    var handlers: [String: (CGPoint, [URL], Int, Bool) -> Bool] = [:]
    private var trackedModifiers = 0
    private var externalDragSequence: Int?
    private var externalDragCancelled = false
    private var escapeMonitor: Any?
    private var hasDropHover = false
    private var activationObserver: NSObjectProtocol?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override init(frame: NSRect) {
        super.init(frame: frame)
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.updateRegistration()
        }
        updateRegistration()
    }
    private func updateRegistration() {
        // Finder can activate the destination while the mouse is still down.
        // Keep the pasteboard registration until that external drag ends.
        guard externalDragSequence == nil else { return }
        // Drag destination lookup is independent of ordinary hitTest. Remove
        // registration while our app is active so UIKit owns all internal
        // drags, including its native online/ZIP promises.
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            clearHover()
            unregisterDraggedTypes()
        } else { registerForDraggedTypes([.fileURL]) }
    }
    deinit {
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
    }
    required init?(coder: NSCoder) { fatalError("Not archived") }
    private func handle(_ sender: NSDraggingInfo, commit: Bool, track: Bool = false) -> NSDragOperation {
        var accepted = false
        defer { if !accepted { clearHover() } }
        guard sender.draggingSource == nil,
              let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return [] }
        // AppKit's external drag tracking does not update NSApp.currentEvent;
        // it can still contain the preceding unmodified keyboard event.
        if track {
            trackExternalDrag(sender.draggingSequenceNumber)
            let flags = NSEvent.modifierFlags
            trackedModifiers = (flags.contains(.option) ? 1 : 0) | (flags.contains(.command) ? 2 : 0)
        }
        guard externalDragSequence == sender.draggingSequenceNumber, !externalDragCancelled else { return [] }
        let modifiers = trackedModifiers
        guard modifiers != 3 else { return [] }
        let location = convert(sender.draggingLocation, from: nil)
        let point = CGPoint(x: location.x / bounds.width,
                            y: (isFlipped ? location.y : bounds.height - location.y) / bounds.height)
        let operation: NSDragOperation = modifiers == 2
            ? (sender.draggingSourceOperationMask.contains(.generic) ? .generic : .move) : .copy
        guard sender.draggingSourceOperationMask.contains(operation) else { return [] }
        for handler in handlers.values where handler(point, urls, modifiers, commit) {
            accepted = true
            hasDropHover = !commit
            return operation
        }
        return []
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        return handle(sender, commit: false, track: true)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { handle(sender, commit: false, track: true) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { !handle(sender, commit: false).isEmpty }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { !handle(sender, commit: true).isEmpty }
    override func draggingExited(_ sender: NSDraggingInfo?) { clearHover() }
    override func draggingEnded(_ sender: NSDraggingInfo) { finishExternalDrag(sender) }
    override func concludeDragOperation(_ sender: NSDraggingInfo?) { finishExternalDrag(sender) }
    private func trackExternalDrag(_ sequence: Int) {
        guard externalDragSequence != sequence else { return }
        externalDragSequence = sequence
        externalDragCancelled = false
        guard escapeMonitor == nil else { return }
        // If Finder brought this window forward during hover, Escape can
        // reach the destination while Finder still offers a drop.
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.externalDragSequence != nil,
                  event.keyCode == UInt16(kVK_Escape) else { return event }
            self.externalDragCancelled = true
            self.clearHover()
            return nil
        }
    }
    private func finishExternalDrag(_ sender: NSDraggingInfo?) {
        guard let sequence = externalDragSequence,
              sender?.draggingSequenceNumber == nil || sender?.draggingSequenceNumber == sequence else { return }
        clearHover()
        externalDragSequence = nil
        externalDragCancelled = false
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
        }
        trackedModifiers = 0
        updateRegistration()
    }
    private func clearHover() {
        guard hasDropHover else { return }
        hasDropHover = false
        for handler in handlers.values { _ = handler(.zero, [], 0, false) }
    }
}

/// Native Quick Look avoids Catalyst's silently invisible document presenter.
/// The downloaded file stays owned until the preview has actually closed.
private final class NativeDocumentPreview: NSWindowController, NSWindowDelegate {
    private var closed: (() -> Void)?
    private let preview: QLPreviewView
    init?(url: URL, closed: @escaping () -> Void) {
        guard let view = QLPreviewView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), style: .normal) else { return nil }
        preview = view; self.closed = closed
        let panel = NSPanel(contentRect: view.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.title = url.lastPathComponent
        panel.isReleasedWhenClosed = false
        panel.contentView = view
        super.init(window: panel)
        panel.delegate = self
        view.shouldCloseWithWindow = false
        view.previewItem = url as NSURL
    }
    required init?(coder: NSCoder) { fatalError("Not archived") }
    func windowWillClose(_ notification: Notification) {
        preview.close()
        let completion = closed; closed = nil; completion?()
    }
    deinit { closed?() }
}

/// AppKit file promises let Finder choose the destination before any network
/// work starts. Unlike Catalyst's lazy file URLs, this never blocks pasteboard
/// resolution waiting for the main actor.
private final class OnlineFilePromise: NSFilePromiseProvider, NSFilePromiseProviderDelegate {
    let token: String
    let name: String
    let writer: (String, URL, @escaping (NSError?) -> Void) -> Void
    var onFinished: ((String) -> Void)?
    init(token: String, name: String, type: String,
         writer: @escaping (String, URL, @escaping (NSError?) -> Void) -> Void) {
        self.token = token; self.name = name; self.writer = writer
        super.init()
        fileType = type; delegate = self
    }
    required init?(coder: NSCoder) { fatalError("Not archived") }
    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + [NSPasteboard.PasteboardType(token)]
    }
    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type.rawValue == token ? Data() : super.pasteboardPropertyList(forType: type)
    }
    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { name }
    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        NSLog("OpenCommander native promise write requested")
        DispatchQueue.main.async { [self] in
            writer(token, url) { [self] error in
                let release = onFinished
                onFinished = nil
                withExtendedLifetime(self) {
                    completionHandler(error)
                    DispatchQueue.main.async { release?(self.token) }
                }
            }
        }
    }
}

private final class OnlineFilePromiseSource: NSObject, NSDraggingSource {
    typealias Writer = (String, URL, @escaping (NSError?) -> Void) -> Void
    typealias Snapshot = (CGPoint) -> (() -> [[String: String]])?
    private var sources: [String: (Snapshot, Writer)] = [:]
    private var monitor: Any?
    private var down: NSEvent?
    private var prepare: (() -> [OnlineFilePromise])?
    private var active: [OnlineFilePromise] = []
    private var pending: [String: (promise: OnlineFilePromise, cleanup: DispatchWorkItem)] = [:]
    func register(_ id: String, items: @escaping Snapshot, write: @escaping Writer) {
        sources[id] = (items, write)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }; return self.handle(event)
        }
    }
    func remove(_ id: String) { sources.removeValue(forKey: id) }
    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    private func handle(_ event: NSEvent) -> NSEvent? {
        if event.type == .leftMouseDown {
            down = event; prepare = nil
            guard let view = event.window?.contentView else { return event }
            let location = view.convert(event.locationInWindow, from: nil)
            let point = CGPoint(x: location.x / view.bounds.width, y: (view.isFlipped ? location.y : view.bounds.height - location.y) / view.bounds.height)
            // Snapshot before UIKit changes selection for the pressed row.
            for (items, writer) in sources.values {
                guard let snapshot = items(point) else { continue }
                prepare = {
                    snapshot().compactMap { entry in
                        guard let token = entry["token"], let name = entry["name"], let type = entry["type"] else { return nil }
                        return OnlineFilePromise(token: token, name: name, type: type, writer: writer)
                    }
                }
                break
            }
            return event
        }
        if event.type == .leftMouseUp { down = nil; prepare = nil; return event }
        guard let start = down, start.window === event.window,
              hypot(event.locationInWindow.x - start.locationInWindow.x,
                    event.locationInWindow.y - start.locationInWindow.y) > 5,
              let view = event.window?.contentView else { return event }
        down = nil
        let location = view.convert(start.locationInWindow, from: nil)
        let promises = prepare?() ?? []
        prepare = nil
        if !promises.isEmpty {
            active = promises
            let draggingItems = active.map { promise -> NSDraggingItem in
                let item = NSDraggingItem(pasteboardWriter: promise)
                let icon = NSWorkspace.shared.icon(for: UTType(promise.fileType) ?? .data)
                item.setDraggingFrame(NSRect(x: location.x, y: location.y, width: 32, height: 32), contents: icon)
                return item
            }
            guard !draggingItems.isEmpty else { return event }
            // UIKit already received the press. AppKit owns the eventual
            // release once the native drag starts, so balance the original
            // input first without generating a click on the pressed row.
            if let window = event.window,
               let release = NSEvent.mouseEvent(with: .leftMouseUp, location: event.locationInWindow,
                   modifierFlags: event.modifierFlags, timestamp: event.timestamp, windowNumber: event.windowNumber,
                   context: nil, eventNumber: event.eventNumber, clickCount: 0, pressure: 0) {
                window.sendEvent(release)
            }
            view.beginDraggingSession(with: draggingItems, event: event, source: self)
            return nil
        }
        return event
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return context == .withinApplication ? [.copy, .move] : .copy
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        NSLog("OpenCommander native drag ended at %@ operation %lu", NSStringFromPoint(screenPoint), operation.rawValue)
        let retained = active; active = []
        guard !operation.isEmpty else { return }
        // Keep delegate-backed providers alive until Finder's asynchronous write
        // completes, with a bounded fallback sweep if Finder never invokes it.
        for promise in retained {
            let token = promise.token
            let cleanup = DispatchWorkItem { [weak self] in
                guard let self, let entry = self.pending[token], entry.promise === promise else { return }
                entry.promise.onFinished = nil
                self.pending.removeValue(forKey: token)
            }
            promise.onFinished = { [weak self] finishedToken in
                guard let self, let entry = self.pending[finishedToken], entry.promise === promise else { return }
                entry.cleanup.cancel()
                self.pending.removeValue(forKey: finishedToken)
            }
            pending[token]?.cleanup.cancel()
            pending[token] = (promise, cleanup)
            DispatchQueue.main.asyncAfter(deadline: .now() + 300, execute: cleanup)
        }
    }
}

private final class SSHPasswordBroker {
    let path: String
    private let descriptor: Int32
    private let directory: URL
    private let lock = NSLock()
    private var closed = false
    init(password: String) throws {
        guard password.utf8.count <= 8192, !password.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\0" }) else { throw RemoteConnection.failure("remote_invalid") }
        directory = URL(fileURLWithPath: "/tmp/oc-ask-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        path = directory.appendingPathComponent("password.sock").path
        descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { try? FileManager.default.removeItem(at: directory); throw RemoteConnection.failure("remote_unavailable") }
        var address = sockaddr_un(); address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        withUnsafeMutableBytes(of: &address.sun_path) { destination in destination.copyBytes(from: bytes.map { UInt8(bitPattern: $0) }) }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(descriptor, 1) == 0 else {
            Darwin.close(descriptor); try? FileManager.default.removeItem(at: directory); throw RemoteConnection.failure("remote_unavailable")
        }
        let server = descriptor
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            defer { lock.lock(); closed = true; Darwin.close(server); lock.unlock() }
            var waiting = pollfd(fd: server, events: Int16(POLLIN), revents: 0)
            guard poll(&waiting, 1, 30_000) > 0, waiting.revents & Int16(POLLIN) != 0 else { return }
            let client = accept(server, nil, nil); guard client >= 0 else { return }
            defer { Darwin.close(client) }
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { return }
            var noSignal: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
            var secret = Array((password + "\n").utf8)
            defer { secret.withUnsafeMutableBytes { if let base = $0.baseAddress { _ = memset_s(base, $0.count, 0, $0.count) } } }
            secret.withUnsafeBytes { bytes in
                var written = 0
                while written < bytes.count {
                    let count = Darwin.write(client, bytes.baseAddress!.advanced(by: written), bytes.count - written)
                    if count <= 0 { break }; written += count
                }
            }
        }
    }
    func stop() {
        lock.lock(); if !closed { shutdown(descriptor, SHUT_RDWR) }; lock.unlock()
        try? FileManager.default.removeItem(at: directory)
    }
}

/// Preserve Catalyst's existing window delegate, including its close decision.
private final class CommanderWindowCloseDelegate: NSObject, NSWindowDelegate {
    weak var previous: NSWindowDelegate?
    let prepare: (@escaping (Bool) -> Void) -> Void
    private var preparing = false
    private var prepared = false

    init(previous: NSWindowDelegate?, prepare: @escaping (@escaping (Bool) -> Void) -> Void) {
        self.previous = previous
        self.prepare = prepare
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if prepared { return previous?.windowShouldClose?(sender) ?? true }
        guard !preparing else { return false }
        preparing = true
        prepare { [weak self, weak sender] ready in
            DispatchQueue.main.async {
                guard let self else { return }
                self.preparing = false
                guard ready, let sender, sender.delegate === self else { return }
                self.prepared = true
                sender.performClose(nil)
                self.prepared = false
            }
        }
        return false
    }

    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || previous?.responds(to: aSelector) == true
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let previous, previous.responds(to: aSelector) { return previous }
        return super.forwardingTarget(for: aSelector)
    }
}

/// Route application-wide Quit through the same saved checkpoint as window close.
private final class CommanderApplicationTerminationDelegate: NSObject, NSApplicationDelegate {
    private let previous: NSApplicationDelegate?
    private let prepare: (@escaping (Bool) -> Void) -> Void
    private var preparing = false

    init(previous: NSApplicationDelegate?, prepare: @escaping (@escaping (Bool) -> Void) -> Void) {
        self.previous = previous
        self.prepare = prepare
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !preparing else { return .terminateLater }
        preparing = true
        prepare { [weak self, weak sender] ready in
            DispatchQueue.main.async {
                guard let self else { return }
                self.preparing = false
                guard let sender else { return }
                guard ready, sender.delegate === self else {
                    sender.reply(toApplicationShouldTerminate: false)
                    return
                }
                let decision = self.previous?.applicationShouldTerminate?(sender) ?? .terminateNow
                // If Catalyst defers as well, its delegate will send the reply.
                if decision != .terminateLater {
                    sender.reply(toApplicationShouldTerminate: decision == .terminateNow)
                }
            }
        }
        return .terminateLater
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || previous?.responds(to: selector) == true
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        if let previous, previous.responds(to: selector) { return previous }
        return super.forwardingTarget(for: selector)
    }
}

/// Native AppKit bundle loaded only by the Mac Catalyst host. Uses public
/// NSWorkspace APIs, the same Launch Services associations as Finder, no shell.
final class DesktopBridge: NSObject, DesktopBridgeProtocol, @unchecked Sendable {
    func renderDrawingSVG(_ data: Data, limit: Int) -> CGImage? {
        DrawingSVG.render(data, limit: limit)
    }
    func makeLocalAccessBookmark(_ url: URL) throws -> Data {
        guard url.isFileURL else { throw CocoaError(.fileReadNoPermission) }
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        var data = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        let scoped = data != nil
        if data == nil { data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) }
        guard data.map({ !$0.isEmpty && $0.count <= 1024 * 1024 }) != false else { throw CocoaError(.fileReadNoPermission) }
        return try JSONSerialization.data(withJSONObject: ["bookmark": data.map { $0.base64EncodedString() } as Any? ?? NSNull(), "scoped": scoped])
    }
    func resolveLocalAccessBookmark(_ data: Data, scoped: Bool) throws -> URL {
        guard !data.isEmpty, data.count <= 1024 * 1024 else { throw CocoaError(.fileReadNoPermission) }
        var stale = false
        var options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
        if scoped { options.insert(.withSecurityScope) }
        return try URL(resolvingBookmarkData: data, options: options, relativeTo: nil, bookmarkDataIsStale: &stale)
    }
    private var fileDropView: NativeFileDropView?
    private var fileDropHandlers: [String: (CGPoint, [URL], Int, Bool) -> Bool] = [:]
    private var fileDropObserver: NSObjectProtocol?
    private var screenObservers: [NSObjectProtocol] = []
    private var mainWindowAppearance: NSAppearance?
    private weak var configuredMainWindow: NSWindow?
    private weak var profileFrameWindow: NSWindow?
    private var windowCloseHandler: ((@escaping (Bool) -> Void) -> Void)?
    private var windowCloseDelegate: CommanderWindowCloseDelegate?
    private var forwardDeleteHandler: ((Bool) -> Bool)?
    private var paneTransferHandler: ((Bool) -> Bool)?
    private var mainWindowKeyMonitor: Any?
    private var terminationDelegate: CommanderApplicationTerminationDelegate?
    private var finderFolderService: ((URL) -> Bool)?
#if DEBUG
    private var acceptanceGeometryApplied = false
#endif
    func registerFileDropTarget(_ identifier: String, handler: @escaping (CGPoint, [URL], Int, Bool) -> Bool) {
        fileDropHandlers[identifier] = handler
        if fileDropObserver == nil {
            fileDropObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] _ in
                self?.installFileDropTarget()
            }
        }
        if screenObservers.isEmpty {
            let notifications = NotificationCenter.default
            screenObservers = [
                notifications.addObserver(forName: NSWindow.didChangeScreenNotification, object: nil, queue: .main) { [weak self] event in
                    guard let window = event.object as? NSWindow, window === self?.configuredMainWindow,
                          !window.styleMask.contains(.fullScreen), let visible = window.screen?.visibleFrame else { return }
                    let frame = window.frame
                    if frame.width > visible.width || frame.height > visible.height {
                        Self.fitRestoredFrame(frame, for: window, within: visible)
                    } else {
                        window.minSize = CommanderMainWindowGeometry.minimumSize(within: visible)
                    }
                },
                notifications.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: NSApp, queue: .main) { [weak self] _ in
                    guard let window = self?.configuredMainWindow else { return }
                    Self.fitRestoredFrame(window.frame, for: window)
                }
            ]
        }
        DispatchQueue.main.async { [weak self] in self?.installFileDropTarget() }
    }
    func registerMainWindowCloseHandler(_ handler: @escaping (@escaping (Bool) -> Void) -> Void) {
        windowCloseHandler = handler
        if terminationDelegate == nil || NSApp.delegate !== terminationDelegate {
            let delegate = CommanderApplicationTerminationDelegate(previous: NSApp.delegate, prepare: handler)
            terminationDelegate = delegate
            NSApp.delegate = delegate
        }
        installFileDropTarget()
    }
    func registerMainWindowForwardDeleteHandler(_ handler: @escaping (Bool) -> Bool) {
        dispatchPrecondition(condition: .onQueue(.main))
        forwardDeleteHandler = handler
        installMainWindowKeyMonitor()
    }
    func registerMainWindowPaneTransferHandler(_ handler: @escaping (Bool) -> Bool) {
        dispatchPrecondition(condition: .onQueue(.main))
        paneTransferHandler = handler
        installMainWindowKeyMonitor()
    }
    private func installMainWindowKeyMonitor() {
        guard mainWindowKeyMonitor == nil else { return }
        mainWindowKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let key = Int(event.keyCode)
            guard key == kVK_ForwardDelete || key == kVK_F5 || key == kVK_F6,
                  let self, !event.isARepeat,
                  let window = self.resolveMainWindow(), window === NSApp.keyWindow, event.window === window,
                  window.attachedSheet == nil, !(window.firstResponder is NSTextView) else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if key == kVK_ForwardDelete {
                // Catalyst's UIKeyCommand.inputDelete handles a different key.
                let removeCompleted = modifiers == [.command, .shift]
                guard modifiers.isEmpty || modifiers == [.shift] || removeCompleted else { return event }
                return self.forwardDeleteHandler?(removeCompleted) == true ? nil : event
            }
            // Keep these file-manager shortcuts in the main window even when a
            // Catalyst file list does not pass function keys up its responder chain.
            guard modifiers.isEmpty else { return event }
            return self.paneTransferHandler?(key == kVK_F6) == true ? nil : event
        }
    }
    private static let mainWindowIdentifier = NSUserInterfaceItemIdentifier("OpenCommanderMainWindow")
    private func resolveMainWindow() -> NSWindow? {
        if let window = configuredMainWindow, window.contentView != nil, NSApp.windows.contains(where: { $0 === window }) {
            return window
        }
        if let identified = NSApp.windows.first(where: { $0.identifier == Self.mainWindowIdentifier && $0.contentView != nil }) {
            return identified
        }
        return NSApp.windows.first(where: { ($0.title == "OpenCommander" || $0.title.hasPrefix("OpenCommander ")) && $0.contentView != nil })
    }
    func setMainWindowDarkMode(_ darkMode: Bool) {
        dispatchPrecondition(condition: .onQueue(.main))
        let name: NSAppearance.Name = darkMode ? .darkAqua : .aqua
        guard let appearance = mainWindowAppearance?.name == name ? mainWindowAppearance : NSAppearance(named: name) else { return }
        mainWindowAppearance = appearance
        // Native title bars and sheets are outside Catalyst's UIKit view hierarchy.
        if NSApp.appearance?.name != name { NSApp.appearance = appearance }
        if let window = resolveMainWindow(), window.appearance?.name != name { window.appearance = appearance }
    }
    private func installFileDropTarget() {
            guard let window = resolveMainWindow(), let content = window.contentView else { return }
            if let appearance = mainWindowAppearance, window.appearance?.name != appearance.name {
                window.appearance = appearance
            }
            if window.identifier != Self.mainWindowIdentifier {
                window.identifier = Self.mainWindowIdentifier
            }
            if let windowCloseHandler, windowCloseDelegate == nil || window.delegate !== windowCloseDelegate {
                let proxy = CommanderWindowCloseDelegate(previous: window.delegate, prepare: windowCloseHandler)
                windowCloseDelegate = proxy
                window.delegate = proxy
            }
            // Use the native screen's work area, which excludes the Dock and menu bar.
            if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
                window.minSize = CommanderMainWindowGeometry.minimumSize(within: visible)
            }
#if DEBUG
            if !acceptanceGeometryApplied, CommanderRuntimeHooks.isMacUITestHost,
               let root = ProcessInfo.processInfo.environment["OPENCOMMANDER_MAC_UI_ROOT"],
               URL(fileURLWithPath: root).resolvingSymlinksInPath().path.hasPrefix("/tmp/OpenCommander-MacUITest-"),
               FileManager.default.fileExists(atPath: root + "/Left"), FileManager.default.fileExists(atPath: root + "/Right") {
                let arguments = ProcessInfo.processInfo.arguments
                let size: NSSize? = arguments.contains("--mac-parity-window-compact") ? NSSize(width: 900, height: 600)
                    : arguments.contains("--mac-parity-window-wide") ? NSSize(width: 1366, height: 768) : nil
                if let size, let screen = window.screen ?? NSScreen.main {
                    acceptanceGeometryApplied = true
                    let requested = NSRect(x: screen.visibleFrame.minX + 20, y: screen.visibleFrame.maxY - size.height - 20,
                                           width: size.width, height: size.height)
                    Self.fitRestoredFrame(requested, for: window, within: screen.visibleFrame)
                }
            }
#endif
            if configuredMainWindow !== window {
                configuredMainWindow = window
#if DEBUG
                // Explicit fixture dimensions must not load or save a user's layout.
                if !acceptanceGeometryApplied { restoreMainWindowFrame(window) }
#else
                restoreMainWindowFrame(window)
#endif
            }
            if fileDropView?.superview !== content {
                fileDropView?.removeFromSuperview()
                let overlay = NativeFileDropView(frame: content.bounds)
                overlay.autoresizingMask = [.width, .height]
                content.addSubview(overlay, positioned: .above, relativeTo: nil)
                fileDropView = overlay
            }
            fileDropView?.handlers = fileDropHandlers
    }
    private func restoreMainWindowFrame(_ window: NSWindow) {
        let notifications = NotificationCenter.default
        for event in Self.profileFrameEvents { notifications.removeObserver(self, name: event, object: nil) }
        for event in Self.profileActivationEvents { notifications.removeObserver(self, name: event, object: nil) }
        profileFrameWindow = nil
        guard CommanderProfile.alternate != nil else {
            window.setFrameUsingName("OpenCommanderMainWindow")
            Self.fitRestoredFrame(window.frame, for: window)
            window.setFrameAutosaveName("OpenCommanderMainWindow")
            return
        }
        // AppKit frame autosave writes to the main bundle's preference suite,
        // even when the autosave name includes an alternate profile ID.
        window.setFrameAutosaveName("")
        window.isRestorable = false
        notifications.addObserver(self, selector: #selector(activateProfileWindowFrame(_:)),
                                  name: NSWindow.didBecomeKeyNotification, object: window)
        notifications.addObserver(self, selector: #selector(activateProfileWindowFrame(_:)),
                                  name: NSApplication.didBecomeActiveNotification, object: NSApp)
        activateProfileWindowFrame(nil)
    }
    private static let profileFrameEvents: [Notification.Name] =
        [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.willCloseNotification]
    private static let profileActivationEvents: [Notification.Name] =
        [NSWindow.didBecomeKeyNotification, NSApplication.didBecomeActiveNotification]

    private static func visibleFrameForRestoration(_ requested: NSRect) -> NSRect? {
        guard [requested.minX, requested.minY, requested.maxX, requested.maxY].allSatisfy(\.isFinite),
              requested.width > 0, requested.height > 0 else { return nil }
        var result: NSRect?
        var largestOverlap: CGFloat = 0
        for screen in NSScreen.screens {
            let visible = screen.visibleFrame
            let overlap = requested.intersection(visible)
            guard overlap.width >= 80, overlap.height >= 40 else { continue }
            let area = overlap.width * overlap.height
            if area > largestOverlap {
                result = visible
                largestOverlap = area
            }
        }
        return result
    }

    private static func fitRestoredFrame(_ requested: NSRect, for window: NSWindow, within visibleFrame: NSRect? = nil) {
        guard !window.styleMask.contains(.fullScreen),
              let visible = visibleFrame ?? visibleFrameForRestoration(requested) ?? window.screen?.visibleFrame
                ?? NSScreen.main?.visibleFrame else { return }
        let minimum = CommanderMainWindowGeometry.minimumSize(within: visible)
        if window.minSize != minimum { window.minSize = minimum }
        let fitted = CommanderMainWindowGeometry.fittedFrame(requested, within: visible)
        if fitted != window.frame { window.setFrame(fitted, display: true) }
    }

    @objc private func activateProfileWindowFrame(_ notification: Notification?) {
        // Catalyst and the window server can arrange a background window
        // after it is created. Wait for its first real presentation before
        // applying or replacing the profile's saved geometry.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.configuredMainWindow, window !== self.profileFrameWindow,
                  window.isKeyWindow, NSApp.isActive, let profile = CommanderProfile.alternate else { return }
            self.profileFrameWindow = window
            let notifications = NotificationCenter.default
            for event in Self.profileActivationEvents { notifications.removeObserver(self, name: event, object: nil) }
            let saved = NSRectFromString(profile.defaults.string(forKey: "mainWindowFrame") ?? "")
            if let visible = Self.visibleFrameForRestoration(saved) {
                Self.fitRestoredFrame(saved, for: window, within: visible)
            } else if window.setFrameUsingName("OpenCommanderMainWindow." + profile.namespace) {
                Self.fitRestoredFrame(window.frame, for: window)
            } else {
                // Catalyst also remembers geometry for its bundle. A brand-new
                // alternate profile must not inherit another profile's layout.
                let requested = NSRect(origin: window.frame.origin, size: window.minSize)
                Self.fitRestoredFrame(requested, for: window, within: window.screen?.visibleFrame)
                window.center()
            }
            profile.defaults.set(NSStringFromRect(window.frame), forKey: "mainWindowFrame")
            for event in Self.profileFrameEvents {
                notifications.addObserver(self, selector: #selector(saveProfileWindowFrame(_:)), name: event, object: window)
            }
        }
    }
    @objc private func saveProfileWindowFrame(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === configuredMainWindow,
              window === profileFrameWindow, let profile = CommanderProfile.alternate else { return }
        profile.defaults.set(NSStringFromRect(window.frame), forKey: "mainWindowFrame")
    }
    func dragModifierKeys() -> Int {
        // Catalyst asks while handling the native drag event. Its flags also
        // cover synthesized/accessibility input, unlike physical keyboard state.
        let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
        return (flags.contains(.option) ? 1 : 0) | (flags.contains(.command) ? 2 : 0) | (flags.contains(.shift) ? 4 : 0)
    }
    private var documentPreview: NativeDocumentPreview?
    func previewFile(_ url: URL, closed: @escaping () -> Void) -> Bool {
        guard Thread.isMainThread, url.isFileURL, FileManager.default.isReadableFile(atPath: url.path),
              let preview = NativeDocumentPreview(url: url, closed: closed) else { return false }
        documentPreview?.close()
        documentPreview = preview
        preview.window?.center()
        preview.showWindow(nil)
        preview.window?.makeKeyAndOrderFront(nil)
        return true
    }
    private let onlineDragSource = OnlineFilePromiseSource()
    func registerOnlineDragSource(_ identifier: String, items: @escaping (CGPoint) -> (() -> [[String: String]])?,
                                  write: @escaping (String, URL, @escaping (NSError?) -> Void) -> Void) {
        onlineDragSource.register(identifier, items: items, write: write)
    }
    func removeOnlineDragSource(_ identifier: String) { onlineDragSource.remove(identifier) }
    override init() {
        super.init()
        terminationObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
            object: nil, queue: nil) { [weak self] _ in self?.shutdownCloudOperations() }
        if #available(macOS 15.4, *), CommanderProfile.alternate == nil {
            NTFSExtensionRegistration.start()
            NTFSAutoMount.shared.start()
        }
    }
    func showNTFSWriteSettings() { NTFSAutoMount.shared.showSettings(startSetup: true) }
    private var applicationPanel: NSOpenPanel?
    private var locationPanel: NSOpenPanel?
    private var archivePanel: NSSavePanel?
    private let remoteLock = NSLock()
    private var remoteTasks: [String: Process] = [:]
    private var cancelledRemote = Set<String>()
    private let cloudRunner = RcloneProcessRunner()
    private var terminationObserver: NSObjectProtocol?
    deinit {
        for observer in screenObservers { NotificationCenter.default.removeObserver(observer) }
        if let terminationObserver { NotificationCenter.default.removeObserver(terminationObserver) }
        if let mainWindowKeyMonitor { NSEvent.removeMonitor(mainWindowKeyMonitor) }
        usbNotificationIterators.forEach { IOObjectRelease($0) }
        if let usbNotificationPort { IONotificationPortDestroy(usbNotificationPort) }
    }
    func shutdownCloudOperations() { cloudRunner.shutdown() }
    func stableVolumeIdentity(_ url: URL) -> String? { VolumeIdentity.nativeToken(at: url) }
    func loopbackNFSExportIdentity(_ url: URL) -> String? { VolumeIdentity.nativeLoopbackNFSExport(at: url) }
    func loopbackNFSServerPort(_ url: URL) -> NSNumber? {
        VolumeIdentity.nativeLoopbackNFSServerPort(at: url).map { NSNumber(value: $0) }
    }
    func chooseCloudConfiguration(title: String, completion: @escaping (URL?) -> Void) {
        guard locationPanel == nil else { completion(nil); return }
        let panel = NSOpenPanel(); locationPanel = panel
        panel.title = title; panel.canChooseFiles = true; panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { [weak self] result in
            self?.locationPanel = nil; completion(result == .OK ? panel.url : nil)
        }
    }
    func cancelCloudOperation(_ requestID: String) { cloudRunner.cancel(requestID) }
    func cloudIdentity(_ connection: Data, cancellation: Progress, completion: @escaping (String?, NSError?) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            do {
                guard connection.count <= 64 * 1024 else { throw CloudConnection.failure("cloud_invalid") }
                let profile = try JSONDecoder().decode(CloudConnection.self, from: connection)
                let identity = try CloudConfigurationLease.readIdentity(profile) {
                    if cancellation.isCancelled { throw CancellationError() }
                }
                DispatchQueue.main.async { completion(identity, nil) }
            } catch { DispatchQueue.main.async { completion(nil, error as NSError) } }
        }
    }
    private func cloudBindingAcceptanceRoot(_ profile: CloudConnection) throws -> URL? {
        if let alternate = CommanderProfile.alternate { return alternate.directory.appendingPathComponent("CloudPins") }
#if DEBUG
        if CommanderRuntimeHooks.isMacUITestHost,
           ProcessInfo.processInfo.arguments.contains("--mac-parity-online-binding") {
            guard let path = ProcessInfo.processInfo.environment["OPENCOMMANDER_MAC_UI_ROOT"],
                  let physical = realpath(path, nil) else { throw CloudConnection.failure("cloud_invalid") }
            defer { free(physical) }
            // Match AppDelegate's POSIX canonical test root. Catalyst URL
            // resolution may map /private/tmp to /tmp even though the strict
            // fixture/profile was created with the physical /private/tmp path.
            let root = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
            guard root.path.hasPrefix("/private/tmp/OpenCommander-MacUITest-"),
                  UUID(uuidString: String(root.lastPathComponent.dropFirst("OpenCommander-MacUITest-".count))) != nil,
                  profile.remote == "fixture", profile.kind == "drive",
                  profile.configPath == root.appendingPathComponent("binding.conf").path,
                  try Data(contentsOf: root.appendingPathComponent("BindingFixture.txt")) == Data("synthetic binding fixture\n".utf8)
            else { throw CloudConnection.failure("cloud_invalid") }
            return root.appendingPathComponent("BindingPins")
        }
#endif
        return nil
    }
    func previewCloudBinding(_ connection: Data, completion: @escaping (Data?, NSError?) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            do {
                guard connection.count <= 64 * 1024 else { throw CloudConnection.failure("cloud_invalid") }
                let profile = try JSONDecoder().decode(CloudConnection.self, from: connection)
                let data = try CloudConfigurationLease.previewRebind(profile, root: self.cloudBindingAcceptanceRoot(profile))
                DispatchQueue.main.async { completion(data, nil) }
            } catch { DispatchQueue.main.async { completion(nil, error as NSError) } }
        }
    }
    func confirmCloudBinding(_ connection: Data, preview: Data, completion: @escaping (NSError?) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            do {
                guard connection.count <= 64 * 1024, preview.count <= 4096 else { throw CloudConnection.failure("cloud_invalid") }
                let profile = try JSONDecoder().decode(CloudConnection.self, from: connection)
                try CloudConfigurationLease.confirmRebind(profile, preview: preview, root: self.cloudBindingAcceptanceRoot(profile))
                DispatchQueue.main.async { completion(nil) }
            } catch { DispatchQueue.main.async { completion(error as NSError) } }
        }
    }
    func cloudSetup(_ requestID: String, connection: Data, state: String?, answer: String?, password: Bool, oauthClient: Data?,
                    browser: @escaping (URL) -> Void, completion: @escaping (Data?, NSError?) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            defer { self.cloudRunner.finish(requestID) }
            do {
                guard UUID(uuidString: requestID) != nil, connection.count <= 64 * 1024,
                    (state?.utf8.count ?? 0) <= 8192, state?.contains("\0") != true,
                    (answer?.utf8.count ?? 0) <= 8192, answer?.contains("\0") != true,
                    (oauthClient?.count ?? 0) <= 16 * 1024, oauthClient == nil || state == nil else { throw CloudConnection.failure("cloud_invalid") }
                let profile = try JSONDecoder().decode(CloudConnection.self, from: connection)
                try profile.validate()
                let base = CommanderProfile.alternate?.directory ?? FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Application Support/OpenCommander")
                let root = base.appendingPathComponent("CloudSetup", isDirectory: true)
                let directory = root.appendingPathComponent(profile.id, isDirectory: true)
                let configuration = directory.appendingPathComponent("rclone.conf")
                guard profile.configPath == configuration.path, profile.remote == "oc_" + profile.id.replacingOccurrences(of: "-", with: "").lowercased() else {
                    throw CloudConnection.failure("cloud_invalid")
                }
                for path in [root, directory] {
                    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    var info = stat()
                    guard lstat(path.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(),
                        info.st_mode & 0o077 == 0, CloudConfigurationValidator.hasPhysicalSpelling(path) else {
                        throw CloudConnection.failure("cloud_config_private")
                    }
                }
                let descriptor = open(configuration.path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
                guard descriptor >= 0 else { throw CloudConnection.failure("cloud_config_private") }
                var info = stat()
                let valid = fstat(descriptor, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && info.st_uid == geteuid() && info.st_mode & 0o077 == 0 && info.st_size <= 1024 * 1024
                close(descriptor)
                guard valid else { throw CloudConnection.failure("cloud_config_private") }
                let binary = try RcloneRuntime(runner: self.cloudRunner).executable(id: requestID, flavor: profile.kind == "iclouddrive" ? .iCloud : .standard)
                var environment = ["RCLONE_CONFIG_" + profile.remote.uppercased() + "_CONFIG_AUTH_NO_BROWSER": "true"]
                var arguments = ["--config", configuration.path, "config"]
                let client = try oauthClient.map { try PublicCloudOAuth.decode($0, kind: profile.kind) }
                if let client, client.pkce {
                    guard info.st_size == 0 else { throw CloudConnection.failure("cloud_config_changed") }
                    let token = try NativeCloudOAuth.authorize(kind: profile.kind, client: client,
                        check: { try self.cloudRunner.check(requestID) }, browser: { url in DispatchQueue.main.async { browser(url) } })
                    try self.cloudRunner.check(requestID)
                    try NativeCloudOAuth.seed(profile: profile, client: client, token: token)
                } else if let client {
                    try NativeCloudOAuth.seedGoogle(profile: profile, client: client)
                }
                if let state, !state.isEmpty {
                    environment["RCLONE_STATE"] = state
                    var result = answer ?? ""
                    if password && state.hasPrefix("*all-set,") {
                        guard !result.contains(where: \.isNewline) else { throw CloudConnection.failure("cloud_invalid") }
                        let encoded = try self.cloudRunner.run(binary, ["obscure", "-"], id: requestID, timeout: 10,
                            maximumOutput: 16384, input: Data((result + "\n").utf8))
                        result = String(decoding: encoded, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard CloudConfigurationValidator.obscured(result) else { throw CloudConnection.failure("cloud_icloud_incomplete") }
                    }
                    environment["RCLONE_RESULT"] = result
                    arguments += ["update", profile.remote, "--continue", "--non-interactive"]
                } else {
                    if client != nil {
                        arguments += ["update", profile.remote, "--non-interactive"]
                    } else {
                        guard info.st_size == 0 else { throw CloudConnection.failure("cloud_config_changed") }
                        arguments += ["create", profile.remote, profile.kind, "--non-interactive"]
                    }
                    if profile.kind == "iclouddrive" { arguments.append("--all") }
                }
                let response = try self.cloudRunner.run(binary, arguments, id: requestID, timeout: 600,
                    maximumOutput: 256 * 1024, environment: environment, browser: { url in DispatchQueue.main.async { browser(url) } }, setupKind: profile.kind)
                let question = try CloudSetupQuestion.decode(response, kind: profile.kind)
                guard chmod(configuration.path, 0o600) == 0 else { throw CloudConnection.failure("cloud_config_private") }
                if question.complete { _ = try CloudConfigurationValidator.identity(profile) }
                let validatedResponse = question.hasRetryQuestion(kind: profile.kind) ? try JSONEncoder().encode(question) : response
                DispatchQueue.main.async { completion(validatedResponse, nil) }
            } catch { DispatchQueue.main.async { completion(nil, error as NSError) } }
        }
    }
    func cloudOperation(_ requestID: String, connection: Data, operation: String, path: String,
                        destination: String?, localURL: URL?, completion: @escaping (Data?, NSError?) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            defer { self.cloudRunner.finish(requestID) }
            var lease: CloudConfigurationLease?
            var launchedSharingCommand = false
#if DEBUG
            var traceProvider = "unknown"
            var traceStage = "configuration"
#endif
            do {
                guard UUID(uuidString: requestID) != nil, connection.count <= 64 * 1024 else { throw CloudConnection.failure("cloud_invalid") }
                var profile = try JSONDecoder().decode(CloudConnection.self, from: connection)
#if DEBUG
                if CloudConnection.kinds.contains(profile.kind) { traceProvider = profile.kind }
#endif
                if operation != "profiles" {
                    lease = try CloudConfigurationLease(profile, check: { try self.cloudRunner.check(requestID) })
                    profile = lease!.profile
                }
                if operation == "provider-trash" {
                    guard let lease, localURL == nil, let destination, destination.utf8.count <= 8192,
                          CloudConnection.validRelative(path), !path.isEmpty, path.utf8.count <= 4096 else {
                        throw CloudConnection.failure("cloud_invalid")
                    }
                    let selection = try JSONDecoder().decode(CloudTrashSelection.self, from: Data(destination.utf8))
                    guard selection.configurationIdentity == lease.identity else { throw CloudConnection.failure("cloud_config_changed") }
                    let command = selection.directory ? "trash-folder" : "trash-file"
                    let arguments = try RcloneCommandPlan.arguments(profile: profile, operation: command, path: path)
                    if ["drive", "onedrive", "dropbox"].contains(profile.kind) { try lease.validateStorageConfiguration() }
                    let flavor: RcloneRuntime.Flavor = profile.kind == "iclouddrive" ? .iCloudProof : .standard
                    let binary = try RcloneRuntime(runner: self.cloudRunner).executable(id: requestID, flavor: flavor)
                    let parent = (path as NSString).deletingLastPathComponent
                    let listing = try self.cloudRunner.run(binary,
                        RcloneCommandPlan.arguments(profile: profile, operation: "list", path: parent),
                        id: requestID, timeout: 60, maximumOutput: 32 * 1024 * 1024)
                    try selection.validate(in: listing, name: (path as NSString).lastPathComponent, kind: profile.kind)
                    try lease.checkSource()
                    _ = try self.cloudRunner.run(binary, arguments, id: requestID, timeout: 60, maximumOutput: 1024 * 1024)
                    try lease.commit()
                    DispatchQueue.main.async { completion(nil, nil) }; return
                }
                if operation == "link" {
                    guard ["drive", "onedrive", "dropbox"].contains(profile.kind), let lease,
                          localURL == nil, let destination, destination.utf8.count <= 8192 else {
                        throw CloudConnection.failure("cloud_invalid")
                    }
                    let target = try JSONDecoder().decode(CloudShareTarget.self, from: Data(destination.utf8))
                    guard target.configurationIdentity == lease.identity else { throw CloudConnection.failure("cloud_config_changed") }
                    try lease.validateStorageConfiguration()
                    if try lease.storageTokenNeedsRefresh() {
                        let binary = try RcloneRuntime(runner: self.cloudRunner).executable(id: requestID)
                        _ = try self.cloudRunner.run(binary, RcloneCommandPlan.arguments(profile: profile, operation: "stat", path: ""),
                            id: requestID, timeout: 30, maximumOutput: 1024 * 1024)
                    }
                    let provider: CloudStorageMetadataHTTP.Provider = profile.kind == "drive" ? .google : profile.kind == "onedrive" ? .oneDrive : .dropbox
                    let http = CloudStorageMetadataHTTP(provider: provider); defer { http.close() }
                    let deadline = ProcessInfo.processInfo.systemUptime + (profile.kind == "dropbox" ? 900 : 60)
                    let url = try lease.createShare(path: path, target: target, http: http, check: {
                        try self.cloudRunner.check(requestID)
                        guard ProcessInfo.processInfo.systemUptime < deadline else { throw CloudConnection.failure("cloud_timeout") }
                    }, didLaunch: { launchedSharingCommand = true })
                    try lease.commit()
                    let response = Data(url.absoluteString.utf8)
                    DispatchQueue.main.async { completion(response, nil) }; return
                }
                if operation == "google-native-rename" {
                    guard profile.kind == "drive", let lease, localURL == nil, let destination,
                          destination.utf8.count <= 16 * 1024 else { throw CloudConnection.failure("cloud_invalid") }
                    let request = try JSONDecoder().decode(GoogleNativeDocumentRename.self, from: Data(destination.utf8))
                    try request.validate()
                    guard request.configurationIdentity == lease.identity else { throw CloudConnection.failure("cloud_config_changed") }
                    let binary = try RcloneRuntime(runner: self.cloudRunner).executable(id: requestID)
                    if try lease.storageTokenNeedsRefresh() {
                        _ = try self.cloudRunner.run(binary, RcloneCommandPlan.arguments(profile: profile, operation: "stat", path: ""),
                            id: requestID, timeout: 30, maximumOutput: 1024 * 1024)
                    }
                    let http = GoogleDriveMetadataHTTP(); defer { http.close() }
                    let revision = try lease.renameGoogleNativeDocument(path: path, request: request, http: http, listing: { parent in
                        try self.cloudRunner.run(binary, RcloneCommandPlan.arguments(profile: profile, operation: "list", path: parent),
                            id: requestID, timeout: 60, maximumOutput: 32 * 1024 * 1024)
                    }, check: { try self.cloudRunner.check(requestID); try lease.checkSource() })
                    try lease.commit()
                    let data = try JSONEncoder().encode(revision)
                    DispatchQueue.main.async { completion(data, nil) }; return
                }
                if operation == "storage-tree" {
                    guard profile.kind == "iclouddrive", !path.isEmpty, destination == nil, localURL == nil,
                          let lease else { throw CloudConnection.failure("cloud_invalid") }
                    let binary = try RcloneRuntime(runner: self.cloudRunner).executable(id: requestID, flavor: .iCloudProof)
                    let tree = try ICloudBackendTreeProof.resolve(profile: profile, path: path, configurationIdentity: lease.identity) { arguments, outputLimit in
                        try lease.checkSource()
                        return try self.cloudRunner.run(binary, arguments, id: requestID, timeout: 120, maximumOutput: outputLimit)
                    }
                    try self.cloudRunner.check(requestID)
                    try lease.commit()
                    let data = try JSONEncoder().encode(tree)
                    DispatchQueue.main.async { completion(data, nil) }; return
                }
                if operation == "storage" || operation == "storage-entry" {
#if DEBUG
                    traceStage = "storage-metadata"
#endif
                    let entry = operation == "storage-entry"
                    guard entry ? (CloudConnection.validRelative(path) && path.utf8.count <= 4096) : path.isEmpty,
                          destination == nil, localURL == nil, let lease else { throw CloudConnection.failure("cloud_invalid") }
                    if profile.kind == "iclouddrive" {
                        let binary = try RcloneRuntime(runner: self.cloudRunner).executable(id: requestID, flavor: .iCloudProof)
                        let root = try ICloudBackendPathProof.resolve(profile: profile, path: path, configurationIdentity: lease.identity, entry: entry) { arguments, outputLimit in
                            try lease.checkSource()
                            return try self.cloudRunner.run(binary, arguments, id: requestID, timeout: 60, maximumOutput: outputLimit)
                        }
                        try self.cloudRunner.check(requestID)
                        try lease.commit()
                        let data = try JSONEncoder().encode(root)
                        DispatchQueue.main.async { completion(data, nil) }; return
                    }
                    try lease.validateStorageConfiguration()
                    // The existing backend performs its normal access-token
                    // refresh on the private lease. Do not confuse an expired
                    // access token with a revoked persistent Google login.
                    let binary = try RcloneRuntime(runner: self.cloudRunner).executable(id: requestID)
                    func refreshToken() throws {
                        _ = try self.cloudRunner.run(binary, RcloneCommandPlan.arguments(profile: profile, operation: "stat", path: ""),
                            id: requestID, timeout: 30, maximumOutput: 1024 * 1024)
                    }
                    let provider: CloudStorageMetadataHTTP.Provider = profile.kind == "drive" ? .google : profile.kind == "onedrive" ? .oneDrive : .dropbox
                    let http = CloudStorageMetadataHTTP(provider: provider); defer { http.close() }
                    let deadline = ProcessInfo.processInfo.systemUptime + (profile.kind == "dropbox" ? 900 : 60)
                    func check() throws {
                        try self.cloudRunner.check(requestID)
                        guard ProcessInfo.processInfo.systemUptime < deadline else { throw CloudConnection.failure("cloud_timeout") }
                    }
                    func resolveRoot() throws -> CloudStorageRoot {
                        try lease.storageRoot(entryPath: entry ? path : nil, get: { token, resource, query in
                            try http.get(token: token, resource: resource, query: query, check: check)
                        }, readDropbox: { token, resource, body, namespace in
                            try http.readDropbox(token: token, resource: resource, body: body, namespace: namespace, check: check)
                        }, check: check)
                    }
                    let root = try CloudStorageAccessTokenPolicy.resolve(refreshInitially: lease.storageTokenNeedsRefresh(),
                        refresh: refreshToken, read: resolveRoot)
                    if entry && !path.isEmpty {
#if DEBUG
                        traceStage = "storage-backend-cross-check"
#endif
                        let parentPath = (path as NSString).deletingLastPathComponent
                        let parent = try self.cloudRunner.run(binary, RcloneCommandPlan.arguments(profile: profile, operation: "stat", path: parentPath),
                            id: requestID, timeout: 30, maximumOutput: 1024 * 1024)
                        let listing = try self.cloudRunner.run(binary, RcloneCommandPlan.arguments(profile: profile, operation: "list", path: parentPath),
                            id: requestID, timeout: 60, maximumOutput: 32 * 1024 * 1024)
                        if profile.kind == "onedrive" { try OneDriveEntryBackendProof.validate(root, path: path, parent: parent, listing: listing) }
                        else if profile.kind == "dropbox" { try DropboxEntryBackendProof.validate(root, path: path, parent: parent, listing: listing) }
                        else { try GoogleEntryBackendProof.validate(root, path: path, parent: parent, listing: listing) }
#if DEBUG
                        traceStage = "storage-metadata-recheck"
#endif
                        guard try resolveRoot() == root else { throw CloudConnection.failure("cloud_changed") }
                    }
#if DEBUG
                    traceStage = "configuration-commit"
#endif
                    try lease.commit()
                    let data = try JSONEncoder().encode(root)
                    DispatchQueue.main.async { completion(data, nil) }; return
                }
                guard operation != "icloud-path-proof", operation != "icloud-tree-proof" else { throw CloudConnection.failure("cloud_invalid") }
                var arguments = try RcloneCommandPlan.arguments(profile: profile, operation: operation, path: path, destination: destination, local: localURL)
                var info = stat()
                guard lstat(profile.configPath, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                    info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw CloudConnection.failure("cloud_config_private") }
                if operation != "profiles" {
                    let descriptor = open(profile.configPath, O_RDONLY | O_NOFOLLOW)
                    guard descriptor >= 0 else { throw CloudConnection.failure("cloud_config_private") }
                    let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                    defer { try? file.close() }
                    var opened = stat()
                    guard fstat(descriptor, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG,
                        opened.st_uid == geteuid(), opened.st_mode & 0o077 == 0,
                        opened.st_size > 0, opened.st_size <= 1024 * 1024,
                        opened.st_dev == info.st_dev, opened.st_ino == info.st_ino else { throw CloudConnection.failure("cloud_config_private") }
                    let configuration = try file.read(upToCount: 1024 * 1024 + 1) ?? Data()
                    try CloudConfigurationValidator.validate(configuration, profile: profile)
                }
                let flavor: RcloneRuntime.Flavor = profile.kind == "iclouddrive" && operation != "profiles" ? .iCloud : .standard
                let binary = try RcloneRuntime(runner: self.cloudRunner).executable(id: requestID, flavor: flavor)
                if operation == "profiles" {
                    let profiles = try self.cloudRunner.run(binary, try RcloneCommandPlan.arguments(profile: profile, operation: "profiles", path: ""), id: requestID)
                    let available = try JSONDecoder().decode([RcloneRemoteInfo].self, from: profiles)
                    guard available.count <= 1000 else { throw CloudConnection.failure("cloud_limit") }
                    let supported = available.filter { CloudConnection.kinds.contains($0.type) && $0.source == "file" }
                    let data = try JSONEncoder().encode(supported)
                    DispatchQueue.main.async { completion(data, nil) }; return
                }
                // The bounded, private configuration was already parsed above:
                // selected section exists exactly once and has the exact type.
                // Running listremotes again adds a child process per request but
                // no account/content evidence. Keep lease checks around IO.
                try lease?.checkSource()
                if ["copy", "rename"].contains(operation) {
#if DEBUG
                    traceStage = "mutation-stat"
#endif
                    let metadata = try self.cloudRunner.run(binary, RcloneCommandPlan.arguments(profile: profile, operation: "stat", path: path), id: requestID)
                    try lease?.checkSource()
                    let item = try JSONDecoder().decode(RcloneListingItem.self, from: metadata)
                    if item.IsDir { arguments = try RcloneCommandPlan.arguments(profile: profile, operation: operation + "tree", path: path, destination: destination) }
                }
                let downloading = RcloneCommandPlan.downloadOperations.contains(operation)
                if downloading {
                    guard let localURL, CloudConfigurationLease.permitsNewDownloadDestination(localURL) else {
                        throw CloudConnection.failure("cloud_invalid")
                    }
                } else if operation == "upload" {
                    guard let localURL, lstat(localURL.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw CloudConnection.failure("cloud_invalid") }
                }
                try lease?.checkSource()
#if DEBUG
                traceStage = "backend-command"
#endif
                func runCommand() throws -> Data {
                    if operation == "capacity" {
                        return try self.cloudRunner.run(binary, arguments, id: requestID, timeout: 20, maximumOutput: 65536)
                    }
                    return try self.cloudRunner.run(binary, arguments, id: requestID,
                        timeout: downloading || ["upload", "copy", "rename"].contains(operation) ? 900 : 60)
                }
                let data: Data
                if let lease, operation == "list" || operation == "stat" || operation == "capacity" {
                    data = try lease.retryRejectedRead(check: { try self.cloudRunner.check(requestID) }, read: runCommand)
                } else {
                    data = try runCommand()
                }
#if DEBUG
                traceStage = "configuration-commit"
#endif
                try lease?.commit()
                DispatchQueue.main.async { completion(data, nil) }
            } catch {
                var failure = CloudProviderErrors.savedSessionRecovery(error, renewable: lease?.hasRenewableOAuthCredential == true)
                // A failed request may still have legitimately rotated its
                // refresh token. Preserve that rotation only with the same pin.
                do { try lease?.commit() } catch { failure = error }
                let result = CloudProviderErrors.sharingFailure(failure, afterLaunch: launchedSharingCommand)
#if DEBUG
                if CommanderRuntimeHooks.isMacUITestHost,
                   ProcessInfo.processInfo.arguments.contains("--mac-parity-cloud-error-trace") {
                    let knownOperations = ["list", "stat", "download", "upload", "copy", "rename", "storage", "storage-entry"]
                    let name = knownOperations.contains(operation) ? operation : "other"
                    let status = (result.userInfo[CloudStorageAccessTokenPolicy.statusKey] as? Int)
                        ?? (result.userInfo[RcloneProcessRunner.qaHTTPStatusKey] as? Int) ?? 0
                    // Never log paths, configuration, provider response bodies or error descriptions.
                    NSLog("OpenCommander QA cloud failure: provider=%@ operation=%@ stage=%@ code=%ld http=%ld",
                          traceProvider, name, traceStage, result.code, status)
                }
#endif
                DispatchQueue.main.async { completion(nil, result) }
            }
        }
    }
    private func readBoundedOutput(from handle: FileHandle, limit: Int, process: Process, limitError: Error) throws -> Data {
        var data = Data()
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            guard chunk.count <= limit - data.count else {
                if process.isRunning { process.terminate() }
                process.waitUntilExit()
                throw limitError
            }
            data.append(chunk)
        }
        return data
    }

    var sshAskPassURL = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("OpenCommanderSSHAskPass")
    func remoteHostKeys(_ connection: Data, completion: @escaping (String?, NSError?) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            do {
                let profile = try JSONDecoder().decode(RemoteConnection.self, from: connection); try profile.validate()
                let process = Process(), pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keyscan")
                process.arguments = ["-T", "5", "-p", String(profile.port), "-t", "ed25519,ecdsa,rsa", profile.host]
                process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
                try process.run()
                let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15, execute: timeout)
                defer { timeout.cancel() }
                let data = try self.readBoundedOutput(from: pipe.fileHandleForReading, limit: 64 * 1024 - 1,
                                                      process: process, limitError: RemoteConnection.failure("remote_ssh_failed"))
                process.waitUntilExit()
                guard process.terminationStatus == 0, let keys = String(data: data, encoding: .utf8) else { throw RemoteConnection.failure("remote_ssh_failed") }
                _ = try RemoteConnection.fingerprints(keys)
                DispatchQueue.main.async { completion(keys, nil) }
            } catch { DispatchQueue.main.async { completion(nil, error as NSError) } }
        }
    }

    func cancelRemoteOperation(_ requestID: String) {
        remoteLock.lock(); cancelledRemote.insert(requestID)
        let task = remoteTasks[requestID]; remoteLock.unlock()
        if task?.isRunning == true { task?.terminate() }
    }

    func remoteOperation(_ requestID: String, connection: Data, password: String?, operation: String,
                         path: String, destination: String?, localURL: URL?, completion: @escaping (Data?, NSError?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let profile = try JSONDecoder().decode(RemoteConnection.self, from: connection)
                try profile.validate()
                try profile.validatePrivateKey()
                guard password?.contains("\0") != true else { throw RemoteConnection.failure("remote_invalid") }
                guard profile.contains(path), destination.map(profile.contains) != false,
                      ["list", "download", "upload", "mkdir", "rename", "delete", "rmdir"].contains(operation) else {
                    throw RemoteConnection.failure("remote_invalid")
                }
                let task = Process(), input = Pipe(), output = Pipe()
                task.standardInput = input; task.standardOutput = output
                let errorPipe = profile.scheme == "sftp" ? Pipe() : nil
                task.standardError = errorPipe.map { $0 as Any } ?? FileHandle.nullDevice
                var payload = ""
                var passwordBroker: SSHPasswordBroker?
                defer { passwordBroker?.stop() }
                if profile.scheme == "sftp" {
                    task.executableURL = URL(fileURLWithPath: "/usr/bin/sftp")
                    // No shell, no user ssh_config hooks, no implicit host-key acceptance.
                    // OpenSSH uses the first value: set BatchMode before -b adds its default.
                    task.arguments = ["-o", "BatchMode=\(profile.passwordAuthentication == true ? "no" : "yes")", "-F", "/dev/null", "-b", "-", "-P", String(profile.port),
                        "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=15",
                        "-o", "IdentitiesOnly=\(profile.keyPath.isEmpty ? "no" : "yes")", "-o", "ForwardAgent=no"]
                    if !profile.keyPath.isEmpty { task.arguments! += ["-i", profile.keyPath] }
                    if profile.passwordAuthentication == true {
                        guard let password, !password.isEmpty, let helper = self.sshAskPassURL,
                              FileManager.default.isExecutableFile(atPath: helper.path) else { throw RemoteConnection.failure("remote_password_missing") }
                        passwordBroker = try SSHPasswordBroker(password: password)
                        task.arguments! += ["-o", "PreferredAuthentications=password", "-o", "PubkeyAuthentication=no", "-o", "NumberOfPasswordPrompts=1"]
                    }
                    if let keys = profile.trustedHostKeys {
                        _ = try RemoteConnection.fingerprints(keys)
                        let base = try CommanderProfile.alternate?.directory ?? FileManager.default.url(
                            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                            .appendingPathComponent("OpenCommander")
                        let directory = base.appendingPathComponent("SSH", isDirectory: true)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                        let knownHosts = directory.appendingPathComponent(profile.id + "-known_hosts")
                        try Data(keys.utf8).write(to: knownHosts, options: .atomic)
                        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: knownHosts.path)
                        let quotedHosts = knownHosts.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                        task.arguments! += ["-o", "UserKnownHostsFile=\"\(quotedHosts)\"", "-o", "GlobalKnownHostsFile=/dev/null"]
                    }
                    let host = profile.host.contains(":") ? "[\(profile.host)]" : profile.host
                    task.arguments! += ["\(profile.user)@\(host)"]
                    func quote(_ value: String) -> String {
                        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
                            .replacingOccurrences(of: "\"", with: "\\\"")
                            .replacingOccurrences(of: "*", with: "\\*")
                            .replacingOccurrences(of: "?", with: "\\?")
                            .replacingOccurrences(of: "[", with: "\\[") + "\""
                    }
                    switch operation {
                    case "list": payload = "ls -lan " + quote(path.hasSuffix("/") ? path : path + "/")
                    case "download", "upload":
                        guard let localURL, localURL.isFileURL, RemoteConnection.validPath(localURL.path) else { throw RemoteConnection.failure("remote_invalid") }
                        payload = operation == "download" ? "get \(quote(path)) \(quote(localURL.path))" : "put \(quote(localURL.path)) \(quote(path))"
                    case "mkdir": payload = "mkdir " + quote(path)
                    case "rename":
                        guard let destination else { throw RemoteConnection.failure("remote_invalid") }
                        payload = "rename \(quote(path)) \(quote(destination))"
                    case "delete": payload = "rm " + quote(path)
                    default: payload = "rmdir " + quote(path)
                    }
                    payload += "\n"
                } else {
                    task.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
                    task.arguments = ["--disable", "--silent", "--show-error", "--fail", "--globoff",
                        "--connect-timeout", "15", "--max-time", "300", "--noproxy", "*", "--ftp-skip-pasv-ip", "--proto", "=ftp", "--config", "-"]
                    if profile.scheme == "ftps" { task.arguments! += ["--ssl-reqd", "--tlsv1.2"] }
                    if profile.scheme == "ftps", let ca = profile.tlsCAPath { task.arguments! += ["--cacert", ca] }
                    var components = URLComponents()
                    components.scheme = "ftp"; components.host = profile.host; components.port = profile.port
                    // Double slash selects an absolute server path instead of the FTP login home.
                    components.path = "/" + (operation == "list" ? (path.hasSuffix("/") ? path : path + "/") : path)
                    guard let address = components.url?.absoluteString else { throw RemoteConnection.failure("remote_invalid") }
                    func config(_ value: String) -> String {
                        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                            .replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\r") + "\""
                    }
                    payload = "user = " + config(profile.user + ":" + (password ?? "")) + "\n"
                    switch operation {
                    case "list": task.arguments! += ["--request", "MLSD"]
                    case "download", "upload":
                        guard let localURL, localURL.isFileURL else { throw RemoteConnection.failure("remote_invalid") }
                        task.arguments! += [operation == "download" ? "--output" : "--upload-file", localURL.path]
                    default:
                        task.arguments! += ["--head"]
                        let commands: [String]
                        switch operation {
                        case "mkdir": commands = ["MKD " + path]
                        case "rename":
                            guard let destination else { throw RemoteConnection.failure("remote_invalid") }
                            commands = ["RNFR " + path, "RNTO " + destination]
                        case "delete": commands = ["DELE " + path]
                        default: commands = ["RMD " + path]
                        }
                        for command in commands { task.arguments! += ["--quote", command] }
                        components.path = "/" + profile.root + "/"
                    }
                    task.arguments! += ["--url", ["list", "download", "upload"].contains(operation) ? address : components.url!.absoluteString]
                }
                var environment = ProcessInfo.processInfo.environment
                environment["LC_ALL"] = "en_US.UTF-8"; environment["LANG"] = "en_US.UTF-8"
                if let passwordBroker, let helper = self.sshAskPassURL {
                    environment["SSH_ASKPASS"] = helper.path; environment["SSH_ASKPASS_REQUIRE"] = "force"
                    environment["DISPLAY"] = "OpenCommander"
                    environment["OPENCOMMANDER_ASKPASS_SOCKET"] = passwordBroker.path
                } else {
                    environment.removeValue(forKey: "SSH_ASKPASS"); environment.removeValue(forKey: "SSH_ASKPASS_REQUIRE")
                    environment.removeValue(forKey: "OPENCOMMANDER_ASKPASS_SOCKET")
                }
                task.environment = environment
                self.remoteLock.lock()
                if self.cancelledRemote.contains(requestID) {
                    self.cancelledRemote.remove(requestID); self.remoteLock.unlock(); throw CancellationError()
                }
                self.remoteTasks[requestID] = task
                do { try task.run() } catch { self.remoteTasks.removeValue(forKey: requestID); self.remoteLock.unlock(); throw error }
                self.remoteLock.unlock()
                let diagnostic = RemoteDiagnosticBuffer(), diagnosticFinished = DispatchSemaphore(value: 0)
                if let errorPipe {
                    try? errorPipe.fileHandleForWriting.close()
                    DispatchQueue.global(qos: .utility).async {
                        defer {
                            try? errorPipe.fileHandleForReading.close()
                            diagnosticFinished.signal()
                        }
                        var buffer = [UInt8](repeating: 0, count: 4096)
                        while true {
                            let count = Darwin.read(errorPipe.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
                            if count < 0 && errno == EINTR { continue }
                            guard count > 0 else { break }
                            diagnostic.append(Data(buffer.prefix(count)))
                        }
                    }
                }
                defer {
                    self.remoteLock.lock(); self.remoteTasks.removeValue(forKey: requestID)
                    self.cancelledRemote.remove(requestID); self.remoteLock.unlock()
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 300) { if task.isRunning { task.terminate() } }
                try input.fileHandleForWriting.write(contentsOf: Data(payload.utf8)); try input.fileHandleForWriting.close()
                var data = Data()
                while let part = try output.fileHandleForReading.read(upToCount: 64 * 1024), !part.isEmpty {
                    data.append(part)
                    if data.count > 16 * 1024 * 1024 { task.terminate(); throw RemoteConnection.failure("remote_limit") }
                }
                task.waitUntilExit()
                if errorPipe != nil { _ = diagnosticFinished.wait(timeout: .now() + 1) }
                self.remoteLock.lock(); let cancelled = self.cancelledRemote.contains(requestID); self.remoteLock.unlock()
                if cancelled { throw CancellationError() }
                guard task.terminationStatus == 0 else {
                    throw RemoteConnection.transportFailure(scheme: profile.scheme, status: task.terminationStatus, diagnostic: diagnostic.data)
                }
                if operation == "list" {
                    guard let text = String(data: data, encoding: .utf8) else { throw RemoteConnection.failure("remote_listing") }
                    data = try JSONEncoder().encode(profile.scheme == "sftp" ? RemoteDirectoryItem.sftp(text) : RemoteDirectoryItem.mlsd(text))
                }
                DispatchQueue.main.async { completion(data, nil) }
            } catch { DispatchQueue.main.async { completion(nil, error as NSError) } }
        }
    }

    func promptForRename(initialName: String, title: String, cancelTitle: String,
                         completion: @escaping (String?) -> Void) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let parent = resolveMainWindow() else { return false }
        guard parent.attachedSheet == nil else { return true }

        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: title)
        alert.addButton(withTitle: cancelTitle).keyEquivalent = "\u{1b}"
        // Use AppKit's field editor for keyboard input and paste in the Mac sheet.
        let name = NSTextField(string: initialName)
        name.frame.size.width = 320
        name.setAccessibilityIdentifier("RenameNameField")
        name.setAccessibilityLabel(title)
        alert.accessoryView = name
        alert.window.initialFirstResponder = name
        alert.beginSheetModal(for: parent) { response in
            completion(response == .alertFirstButtonReturn ? name.stringValue : nil)
        }
        return true
    }

    func chooseArchiveDestination(name: String, directory: URL, title: String, completion: @escaping (URL?) -> Void) {
        guard archivePanel == nil else { completion(nil); return }
        let panel = NSSavePanel()
        archivePanel = panel
        panel.title = title
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = name
        panel.directoryURL = directory
        panel.canCreateDirectories = true
        panel.begin { [weak self] response in
            self?.archivePanel = nil
            completion(response == .OK ? panel.url : nil)
        }
    }

    func chooseLocation(title: String, completion: @escaping (URL?) -> Void) {
        guard locationPanel == nil else { completion(nil); return }
        let panel = NSOpenPanel()
        locationPanel = panel
        panel.title = title
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.begin { [weak self] response in
            self?.locationPanel = nil
            completion(response == .OK ? panel.url : nil)
        }
    }

    private func diskUtility(_ arguments: [String]) throws -> Data {
        try volumeCommand("/usr/sbin/diskutil", arguments)
    }

    private func volumeCommand(_ executable: String, _ arguments: [String], timeout seconds: TimeInterval = 15,
                               input: FileHandle? = nil) throws -> Data {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        let output = Pipe()
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        if let input { task.standardInput = input }
        try task.run()
        let timeout = DispatchWorkItem { if task.isRunning { task.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: timeout)
        defer { timeout.cancel() }
        let limitError = NSError(domain: "OpenCommander.Volumes", code: Int(EFBIG),
            userInfo: [NSLocalizedDescriptionKey: "macOS could not complete the volume operation."])
        let data = try readBoundedOutput(from: output.fileHandleForReading, limit: 16 * 1024 * 1024,
                                         process: task, limitError: limitError)
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
            throw NSError(domain: "OpenCommander.Volumes", code: Int(task.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "macOS could not complete the volume operation."])
        }
        return data
    }

    private func discoverUnmountedVolumes() throws -> [[String: String]] {
        let data = try diskUtility(["list", "-plist", "external"])
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        var result: [[String: String]] = []
        func visit(_ node: [String: Any]) {
            if let identifier = node["DeviceIdentifier"] as? String,
               (node["MountPoint"] as? String ?? "").isEmpty {
                let name = (node["VolumeName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                if let content = node["Content"] as? String, Self.isLinuxPartition(content) {
                    var candidate = ["identifier": identifier, "name": name ?? "Linux", "linuxContent": content]
                    if let uuid = node["DiskUUID"] as? String, UUID(uuidString: uuid) != nil {
                        candidate["partitionUUID"] = uuid
                    }
                    result.append(candidate)
                } else if let name {
                    result.append(["identifier": identifier, "name": name])
                }
            }
            for key in ["Partitions", "APFSVolumes"] {
                (node[key] as? [[String: Any]] ?? []).forEach(visit)
            }
        }
        (plist?["AllDisksAndPartitions"] as? [[String: Any]] ?? []).forEach(visit)
        return result.compactMap { candidate in
            var candidate = candidate
            if let identifier = candidate["identifier"], let entryID = NTFSAccessPolicy.mediaEntryID(device: identifier) {
                candidate["mediaEntryID"] = String(entryID)
            }
            // MBR/Linux type 0x83 has no GPT partition UUID. List it only
            // when this specific attachment can be identified independently.
            if candidate["linuxContent"] != nil, candidate["partitionUUID"] == nil,
               candidate["mediaEntryID"] == nil { return nil }
            return candidate
        }
    }

    private static func isLinuxPartition(_ content: String?) -> Bool {
        content == "Linux Filesystem" || content == "Linux"
    }

    func unmountedVolumes(completion: @escaping ([[String: String]], NSError?) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            do {
                let volumes = try self.discoverUnmountedVolumes()
                DispatchQueue.main.async { completion(volumes, nil) }
            } catch { DispatchQueue.main.async { completion([], error as NSError) } }
        }
    }

    private let volumeMountLock = NSLock()
    private var volumeMounts: [String: (device: [String: String], completions: [(URL?, NSError?) -> Void])] = [:]

    func mountVolume(_ device: [String: String], completion: @escaping (URL?, NSError?) -> Void) {
        guard let identifier = device["identifier"] else {
            completion(nil, CocoaError(.fileNoSuchFile) as NSError)
            return
        }
        let mediaEntryID = device["mediaEntryID"]
        let partitionUUID = device["partitionUUID"]
        let linuxContent = device["linuxContent"]
        let shouldStart = volumeMountLock.withLock {
            if var pending = volumeMounts[identifier] {
                if pending.device["mediaEntryID"] == mediaEntryID,
                   pending.device["partitionUUID"] == partitionUUID,
                   pending.device["linuxContent"] == linuxContent {
                    pending.completions.append(completion)
                    volumeMounts[identifier] = pending
                } else {
                    DispatchQueue.main.async { completion(nil, CocoaError(.fileNoSuchFile) as NSError) }
                }
                return false
            }
            volumeMounts[identifier] = (device, [completion])
            return true
        }
        guard shouldStart else { return }
        DispatchQueue.global(qos: .utility).async {
            do {
                // Re-discover before acting. No shell, no formatting, no forcing
                // read-write mode, and never target an internal/system device.
                guard identifier.range(of: "^disk[0-9]+(s[0-9]+)*$", options: .regularExpression) != nil else {
                    throw CocoaError(.fileNoSuchFile)
                }
                let candidate = try self.discoverUnmountedVolumes().first { $0["identifier"] == identifier }
                let before = try self.volumeInformation(identifier)
                let expectedAttachment = mediaEntryID.flatMap { UInt64($0) }
                func matchesAttachment(_ info: [String: Any]) -> Bool {
                    info["DeviceIdentifier"] as? String == identifier &&
                    info["Internal"] as? Bool == false &&
                    (partitionUUID == nil || info["DiskUUID"] as? String == partitionUUID) &&
                    (linuxContent == nil || (info["Content"] as? String == linuxContent &&
                        (partitionUUID != nil || expectedAttachment != nil))) &&
                    (mediaEntryID == nil || (expectedAttachment != nil && NTFSAccessPolicy.mediaEntryID(device: identifier) == expectedAttachment))
                }
                guard matchesAttachment(before) else {
                    throw CocoaError(.fileNoSuchFile)
                }
                // Finder or Disk Arbitration may have mounted this same
                // attachment after the locations bar listed it.
                if expectedAttachment != nil || partitionUUID != nil, let url = self.mountedVolumeURL(before) {
                    self.finishVolumeMount(identifier, url: url, error: nil)
                    return
                }
                guard let candidate, mediaEntryID == nil || candidate["mediaEntryID"] == mediaEntryID,
                      candidate["partitionUUID"] == partitionUUID, candidate["linuxContent"] == linuxContent,
                      (before["MountPoint"] as? String ?? "").isEmpty else {
                    throw CocoaError(.fileNoSuchFile)
                }
                guard mediaEntryID == nil || NTFSAccessPolicy.mediaEntryID(device: identifier) == expectedAttachment else {
                    throw CocoaError(.fileNoSuchFile)
                }
                guard before["Locked"] as? Bool != true else {
                    throw NSError(domain: "OpenCommander.VolumeMount", code: 1)
                }
                let mountError: NSError?
                do {
                    _ = try self.diskUtility(["mount", identifier])
                    mountError = nil
                } catch {
                    let needsLinuxDriver = Self.isLinuxPartition(before["Content"] as? String)
                        && (before["FilesystemType"] as? String ?? "").isEmpty
                    mountError = NSError(domain: "OpenCommander.VolumeMount", code: needsLinuxDriver ? 4 : 2)
                    if needsLinuxDriver, linuxContent != nil,
                       let current = try? self.volumeInformation(identifier), matchesAttachment(current),
                       (current["MountPoint"] as? String ?? "").isEmpty,
                       current["Locked"] as? Bool != true {
                        let url = try self.mountExt4(identifier) {
                            guard matchesAttachment(try self.volumeInformation(identifier)) else {
                                throw CocoaError(.fileNoSuchFile)
                            }
                        }
                        // Disk Arbitration can lag the kernel mount table
                        // after an explicit FSKit mount.
                        self.finishVolumeMount(identifier, url: url, error: nil)
                        return
                    }
                }
                guard mountError == nil || expectedAttachment != nil || partitionUUID != nil,
                      let info = try? self.volumeInformation(identifier),
                      matchesAttachment(info),
                      linuxContent != nil || info["VolumeUUID"] as? String == before["VolumeUUID"] as? String,
                      let url = self.mountedVolumeURL(info) else {
                    throw mountError ?? NSError(domain: "OpenCommander.VolumeMount", code: 3)
                }
                self.finishVolumeMount(identifier, url: url, error: nil)
            } catch {
                self.finishVolumeMount(identifier, url: nil, error: error as NSError)
            }
        }
    }

    private func mountExt4(_ identifier: String, verifyAttachment: () throws -> Void) throws -> URL {
        let parent = URL(fileURLWithPath: "/private/tmp/OpenCommander-Ext4-" + UUID().uuidString, isDirectory: true)
        let target = parent.appendingPathComponent("ext4", isDirectory: true)
        guard mkdir(parent.path, 0o700) == 0 else { throw CocoaError(.fileWriteNoPermission) }
        var mounted = false
        defer {
            if !mounted {
                _ = rmdir(target.path)
                _ = rmdir(parent.path)
            }
        }
        guard mkdir(target.path, 0o700) == 0 else { throw CocoaError(.fileWriteNoPermission) }
        try verifyAttachment()
        do {
            _ = try volumeCommand("/sbin/mount", ["-F", "-t", "ext4", identifier, target.path])
        } catch {
            throw NSError(domain: "OpenCommander.VolumeMount", code: 4)
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        repeat {
            if ext4MountDevice(at: target) == "/dev/" + identifier {
                mounted = true
                try verifyAttachment()
                return target
            }
            Thread.sleep(forTimeInterval: 0.05)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw NSError(domain: "OpenCommander.VolumeMount", code: 3)
    }

    private func mountedVolumeURL(_ info: [String: Any]) -> URL? {
        guard let path = info["MountPoint"] as? String, path.hasPrefix("/") else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard url.standardizedFileURL.path == path else { return nil }
        if path.hasPrefix("/Volumes/") { return url }
        if let identifier = info["DeviceIdentifier"] as? String, ext4MountDevice(at: url) == "/dev/" + identifier { return url }
        return nil
    }

    private func finishVolumeMount(_ identifier: String, url: URL?, error: NSError?) {
        let callbacks = volumeMountLock.withLock {
            volumeMounts.removeValue(forKey: identifier)?.completions ?? []
        }
        DispatchQueue.main.async {
            for completion in callbacks { completion(url, error) }
        }
    }

    private func volumeInformation(_ identifier: String) throws -> [String: Any] {
        let data = try diskUtility(["info", "-plist", identifier])
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return info
    }

    func isEjectableVolume(_ url: URL) -> Bool {
        ejectableMountURL(url) != nil
    }

    private func ejectableMountURL(_ url: URL) -> URL? {
        guard url.isFileURL else { return nil }
        if let networkMount = networkMountRoot(at: url) { return networkMount }
        if ext4MountDevice(at: url) == nil {
            guard url.standardizedFileURL.path.hasPrefix("/Volumes/"),
                  let values = try? url.resourceValues(forKeys: [.volumeURLKey, .volumeIsInternalKey]),
                  (values.allValues[.volumeURLKey] as? URL)?.standardizedFileURL == url.standardizedFileURL,
                  values.volumeIsInternal != true else { return nil }
        }
        // Disk images may omit Foundation's internal-volume flag. Confirm with
        // Disk Arbitration metadata instead of treating an unknown flag as safe.
        guard let info = try? volumeInformation(url.path),
              (info["Internal"] as? Bool) == false,
              let mountPoint = info["MountPoint"] as? String,
              URL(fileURLWithPath: mountPoint).standardizedFileURL == url.standardizedFileURL
        else { return nil }
        return url
    }

    private func ext4MountDevice(at url: URL) -> String? {
        let requestedPath = mountLookupPath(url.path)
        return mountedFileSystems().first { $0.type == "ext4" &&
            mountLookupPath($0.root.path).utf8.elementsEqual(requestedPath.utf8) &&
            $0.device.range(of: "^/dev/disk[0-9]+s[0-9]+$", options: .regularExpression) != nil }?.device
    }

    private func mountLookupPath(_ path: String) -> Substring {
        // Match the system aliases used in the location list without touching
        // arbitrary symlinks or contacting the mounted filesystem.
        for alias in ["/tmp", "/var", "/etc"] {
            let physical = "/private" + alias
            if path == physical || path.hasPrefix(physical + "/") { return path.dropFirst("/private".count) }
        }
        return path[...]
    }

    private func mountedFileSystems() -> [(device: String, type: String, root: URL)] {
        var mounts: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&mounts, MNT_NOWAIT)
        guard let mounts else { return [] }
        defer { free(mounts) }
        guard count > 0 else { return [] }

        func string<T>(_ field: T) -> String {
            withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        return UnsafeBufferPointer(start: mounts, count: Int(count)).compactMap { mount in
            let path = string(mount.f_mntonname)
            guard path.hasPrefix("/"), path != "/" else { return nil }
            return (string(mount.f_mntfromname), string(mount.f_fstypename),
                    path.withCString { URL(fileURLWithFileSystemRepresentation: $0, isDirectory: true, relativeTo: nil) })
        }
    }

    private func networkMountRoot(at url: URL) -> URL? {
        // Use the mount table's path spelling without standardizing file URLs.
        // Foundation can stat an unresponsive volume during standardization.
        let requestedPath = mountLookupPath(url.path)
        return mountedFileSystems().first {
            ["smbfs", "nfs", "webdav"].contains($0.type) &&
                mountLookupPath($0.root.path).utf8.elementsEqual(requestedPath.utf8)
        }?.root
    }

    private func volumesAffectedByEject(_ mount: URL) throws -> [URL] {
        if let network = networkMountRoot(at: mount) { return [network] }
        let info = try volumeInformation(mount.path)
        let data = try diskUtility(["list", "-plist"])
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        guard info["Internal"] as? Bool == false,
              let mountPoint = info["MountPoint"] as? String,
              URL(fileURLWithPath: mountPoint).standardizedFileURL.path == mount.standardizedFileURL.path,
              let selected = info["DeviceIdentifier"] as? String,
              let disks = plist?["AllDisksAndPartitions"] as? [[String: Any]] else {
            throw CocoaError(.fileReadUnknown)
        }
        return try Self.affectedDiskVolumes(selected: selected, mount: mount, disks: disks,
                                            mounted: mountedFileSystems())
    }

    static func affectedDiskVolumes(selected: String, mount: URL, disks: [[String: Any]],
                                    mounted: [(device: String, type: String, root: URL)]) throws -> [URL] {
        var devices: [String: Set<String>] = [:]
        var paths: [String: URL] = [:]
        func visit(_ node: [String: Any], root: String) {
            guard let id = node["DeviceIdentifier"] as? String else { return }
            devices[root, default: []].insert(id)
            if let path = node["MountPoint"] as? String, path.hasPrefix("/") {
                paths[id] = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            }
            for key in ["Partitions", "APFSVolumes", "APFSPhysicalStores", "MountedSnapshots"] {
                for child in node[key] as? [[String: Any]] ?? [] { visit(child, root: root) }
            }
        }
        for disk in disks {
            if let id = disk["DeviceIdentifier"] as? String { visit(disk, root: id) }
        }
        guard devices.values.contains(where: { $0.contains(selected) }) else { throw CocoaError(.fileReadUnknown) }
        var related: Set<String> = [selected]
        // A synthesized APFS disk shares its physical-store identifiers with
        // the physical disk. Follow both sets to include other partitions and
        // containers on the same device.
        var remaining = Array(devices.values)
        while let index = remaining.firstIndex(where: { !$0.isDisjoint(with: related) }) {
            related.formUnion(remaining.remove(at: index))
        }
        var result: Set<URL> = [mount.standardizedFileURL]
        result.formUnion(related.compactMap { paths[$0] })
        for entry in mounted where entry.device.hasPrefix("/dev/") &&
            related.contains(String(entry.device.dropFirst("/dev/".count))) {
            result.insert(entry.root)
        }
        return result.sorted { $0.path < $1.path }
    }

    func ejectVolume(_ url: URL, refusal: @escaping ([URL]) -> String?, completion: @escaping (NSError?) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            do {
                guard let mount = self.ejectableMountURL(url) else { throw CocoaError(.fileWriteNoPermission) }
                let ext4 = self.ext4MountDevice(at: mount)
                let partition = ext4.map { URL(fileURLWithPath: $0).lastPathComponent }
                let attachment = partition.flatMap { NTFSAccessPolicy.mediaEntryID(device: $0) }
                let volumes = try self.volumesAffectedByEject(mount)
                if let reason = DispatchQueue.main.sync(execute: { refusal(volumes) }) {
                    throw NSError(domain: "OpenCommander.Volumes", code: Int(EBUSY),
                                  userInfo: [NSLocalizedDescriptionKey: reason])
                }
                if let ext4, let partition {
                    guard let attachment, self.ext4MountDevice(at: mount) == ext4,
                          NTFSAccessPolicy.mediaEntryID(device: partition) == attachment else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                    // Disk Arbitration cannot unmount this FSKit module itself.
                    // The non-forced unmount lets macOS refuse an in-use volume.
                    _ = try self.volumeCommand("/sbin/umount", [mount.path])
                    self.removeEmptyExt4Mountpoint(mount)
                    guard NTFSAccessPolicy.mediaEntryID(device: partition) == attachment else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                    _ = try self.diskUtility(["eject", partition])
                } else if let parent = RemoteConnection.webDAVMountParent(mount.path), self.networkMountRoot(at: mount) != nil {
                    _ = try self.volumeCommand("/sbin/umount", [mount.path])
                    _ = rmdir(mount.path)
                    _ = rmdir(parent)
                } else {
                    try NSWorkspace.shared.unmountAndEjectDevice(at: mount)
                }
                DispatchQueue.main.async { completion(nil) }
            } catch { DispatchQueue.main.async { completion(error as NSError) } }
        }
    }

    private func removeEmptyExt4Mountpoint(_ mount: URL) {
        let parent = mount.deletingLastPathComponent()
        let prefix = "OpenCommander-Ext4-"
        guard mount.lastPathComponent == "ext4", parent.deletingLastPathComponent().path == "/private/tmp",
              parent.lastPathComponent.hasPrefix(prefix),
              UUID(uuidString: String(parent.lastPathComponent.dropFirst(prefix.count))) != nil else { return }
        var info = stat()
        guard lstat(parent.path, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 == 0 else { return }
        _ = rmdir(mount.path)
        _ = rmdir(parent.path)
    }

    private var usbNotificationPort: IONotificationPortRef?
    private var usbNotificationIterators: [io_iterator_t] = []

    func observeUSBDevices() {
        guard usbNotificationPort == nil,
              let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        let change: IOServiceMatchingCallback = { _, iterator in
            while case let device = IOIteratorNext(iterator), device != 0 { IOObjectRelease(device) }
            NotificationCenter.default.post(name: .commanderUSBDevicesChanged, object: nil)
        }
        for event in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            guard IOServiceAddMatchingNotification(port, event, IOServiceMatching("IOUSBHostDevice"),
                                                    change, nil, &iterator) == KERN_SUCCESS else { continue }
            // Draining the first batch arms the notification for later changes.
            while case let device = IOIteratorNext(iterator), device != 0 { IOObjectRelease(device) }
            usbNotificationIterators.append(iterator)
        }
        guard !usbNotificationIterators.isEmpty else { IONotificationPortDestroy(port); return }
        usbNotificationPort = port
        IONotificationPortSetDispatchQueue(port, .main)
    }

    func connectedIPhones() -> [String] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }
        var phones: [UInt64] = []
        while case let device = IOIteratorNext(iterator), device != 0 {
            defer { IOObjectRelease(device) }
            let vendor = IORegistryEntryCreateCFProperty(device, "idVendor" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber
            guard vendor?.intValue == 0x05ac,
                  let name = IORegistryEntryCreateCFProperty(device, "USB Product Name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String,
                  name == "iPhone" || name.hasPrefix("iPhone ") else { continue }
            // A registry entry identifies the connection without reading a serial number.
            var id: UInt64 = 0
            if IORegistryEntryGetRegistryEntryID(device, &id) == KERN_SUCCESS {
                phones.append(id)
            }
        }
        return phones.sorted().map { String($0) }
    }

    func openIPhoneMediaImporter(completion: @escaping (Bool) -> Void) {
        let workspace = NSWorkspace.shared
        guard let app = workspace.urlForApplication(withBundleIdentifier: "com.apple.Image_Capture") else {
            completion(false)
            return
        }
        workspace.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration()) { application, error in
            DispatchQueue.main.async { completion(application != nil && error == nil) }
        }
    }

    func installedCloudApplications() -> [[String: String]] {
        [("Google Drive", ["com.google.drivefs"]),
         ("OneDrive", ["com.microsoft.OneDrive", "com.microsoft.OneDrive-mac"]),
         ("Dropbox", ["com.getdropbox.dropbox"]), ("Box", ["com.box.desktop"])].compactMap { name, identifiers in
            guard let url = identifiers.lazy.compactMap({
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
            }).first else { return nil }
            return ["name": name, "path": url.path]
        }
    }

    func registerFinderFolderService(_ handler: @escaping (URL) -> Bool) {
        finderFolderService = handler
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
    }

    @objc(openCommanderFolder:userData:error:)
    func openCommanderFolder(_ pasteboard: NSPasteboard, userData: String?,
                             error: AutoreleasingUnsafeMutablePointer<NSString?>?) {
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [URL], urls.count == 1 else {
            error?.pointee = Bundle.main.localizedString(
                forKey: "Select one folder in Finder.", value: nil, table: "ServicesMenu") as NSString
            return
        }
        guard finderFolderService?(urls[0]) == true else {
            error?.pointee = Bundle.main.localizedString(
                forKey: "OpenCommander could not open the selected folder.", value: nil, table: "ServicesMenu") as NSString
            return
        }
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        configuredMainWindow?.makeKeyAndOrderFront(nil)
    }

    func setFolderApplication(_ application: URL, completion: @escaping (NSError?) -> Void) {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("OpenCommander-FolderRoute-" + UUID().uuidString,
                                                                     isDirectory: true)
        let unverified = NSError(domain: "OpenCommander.FolderAssociation", code: 1)
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            completion(unverified)
            return
        }
        let workspace = NSWorkspace.shared
        let requestedPath = application.resolvingSymlinksInPath().path
        if workspace.urlForApplication(toOpen: folder)?.resolvingSymlinksInPath().path == requestedPath {
            // The request is already satisfied. In particular, Launch
            // Services can reject a request to reassign Finder to itself.
            try? files.removeItem(at: folder)
            completion(nil)
            return
        }
        workspace.setDefaultApplication(at: application, toOpen: .folder) { error in
            DispatchQueue.main.async {
                defer { try? files.removeItem(at: folder) }
                if let error {
                    let failure = error as NSError
                    let cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError ?? failure
                    if cause.domain == NSOSStatusErrorDomain,
                       cause.code == Int(paramErr) || cause.code == Int(kLSUnknownTypeErr) {
                        completion(unverified)
                    } else {
                        completion(failure)
                    }
                    return
                }
                let resolved = workspace.urlForApplication(toOpen: folder)
                let verified = resolved?.resolvingSymlinksInPath().path == requestedPath
                completion(verified ? nil : unverified)
            }
        }
    }

    func verifyFileProviderItem(_ url: URL, inDomainRoot root: URL, completion: @escaping (NSError?) -> Void) {
        Task {
            do {
                let (item, domain) = try await NSFileProviderManager.identifierForUserVisibleFile(at: url)
                let (rootItem, rootDomain) = try await NSFileProviderManager.identifierForUserVisibleFile(at: root)
                guard item != rootItem, item != .rootContainer, item != .trashContainer, domain == rootDomain else {
                    throw CocoaError(.fileWriteNoPermission)
                }
                let name = root.lastPathComponent.lowercased()
                let allowedProviders: Set<String>
                if name.hasPrefix("dropbox") {
                    allowedProviders = ["com.getdropbox.dropbox.fileprovider"]
                } else if name.hasPrefix("onedrive") {
                    allowedProviders = ["com.microsoft.onedrive-mac.fileprovider", "com.microsoft.onedrive.fileprovider"]
                } else {
                    allowedProviders = []
                }
                if !allowedProviders.isEmpty {
                    // A similar display name alone cannot authorize the
                    // provider-specific coordinated deletion.
                    var identifier = [UInt8](repeating: 0, count: 1024)
                    let size = getxattr(root.path, "com.apple.file-provider-domain-id",
                                        &identifier, identifier.count, 0, XATTR_NOFOLLOW)
                    let registered = String(decoding: identifier.prefix(max(size, 0)), as: UTF8.self)
                        .split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
                    guard registered.count == 2, allowedProviders.contains(registered[0].lowercased()) else {
                        throw CocoaError(.fileWriteNoPermission)
                    }
                }
                completion(nil)
            } catch { completion(error as NSError) }
        }
    }

    func openFile(_ url: URL, application: URL?, completion: @escaping (Bool, NSError?) -> Void) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let finished: (NSRunningApplication?, Error?) -> Void = { _, error in
            DispatchQueue.main.async { completion(error == nil, error as NSError?) }
        }
        if let application {
            NSWorkspace.shared.open([url], withApplicationAt: application,
                                    configuration: configuration, completionHandler: finished)
        } else {
            NSWorkspace.shared.open(url, configuration: configuration, completionHandler: finished)
        }
    }

    func alternateWebApplications(for url: URL) -> [URL] {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return [] }
        let workspace = NSWorkspace.shared
        let defaultApplication = workspace.urlForApplication(toOpen: url)?.standardizedFileURL
        return workspace.urlsForApplications(toOpen: url).filter {
            $0.isFileURL && $0.pathExtension.lowercased() == "app" && $0.standardizedFileURL != defaultApplication
        }
    }

    func mountSMBShare(_ url: URL, user: String?, password: String?, completion: @escaping (Int32, URL?) -> Void) {
        // Use the system's authentication UI and default mount location. The
        // completion reports the mount outcome rather than just URL dispatch.
        let options = NSMutableDictionary(dictionary: ["UIOption": "AllowUI"])
        let mountOptions = NSMutableDictionary()
        var request: AsyncRequestID?
        var finished = false
        let status = NetFSMountURLAsync(url as CFURL, nil, user as CFString?, password as CFString?,
                                        options as CFMutableDictionary, mountOptions as CFMutableDictionary,
                                        &request, DispatchQueue.main) { status, _, mountpoints in
            guard !finished else { return }
            finished = true
            let paths = mountpoints as? [String] ?? []
            if (status == 0 || status == EEXIST), let path = paths.first, path.hasPrefix("/") {
                completion(0, URL(fileURLWithPath: path, isDirectory: true))
            } else {
                completion(status == 0 ? ENOENT : status, nil)
            }
        }
        if status != 0 {
            finished = true
            completion(status, nil)
            return
        }
        // NetFS may wait on an unreachable host or its authentication agent.
        // Let the user retry and ignore any stale callback from this request.
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) {
            guard !finished else { return }
            finished = true
            completion(ETIMEDOUT, nil)
            if let request {
                DispatchQueue.global(qos: .utility).async { NetFSMountURLCancel(request) }
            }
        }
    }

    func mountWebDAVShare(_ url: URL, user: String?, password: String?, completion: @escaping (URL?, NSError?) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            do {
                let mount = try self.connectWebDAV(url, user: user, password: password)
                DispatchQueue.main.async { completion(mount, nil) }
            } catch {
                DispatchQueue.main.async { completion(nil, error as NSError) }
            }
        }
    }

    private func connectWebDAV(_ url: URL, user: String?, password: String?) throws -> URL {
        guard let address = RemoteConnection.webDAVAddress(url.absoluteString),
              let host = address.host, RemoteConnection.validName(host) else {
            throw RemoteConnection.failure("remote_webdav_invalid")
        }
        guard RemoteConnection.validWebDAVCredentials(user: user, password: password) else {
            throw RemoteConnection.failure("remote_webdav_credentials")
        }
        if let existing = mountedFileSystems().first(where: {
            $0.type == "webdav" && RemoteConnection.matchesWebDAVMount($0.device, address: address)
        }) {
            // Entered credentials must never appear to succeed by opening an
            // already authenticated mount belonging to another login.
            if user != nil { throw RemoteConnection.failure("remote_webdav_already_mounted") }
            return existing.root
        }
        let parent = "/private/tmp/" + RemoteConnection.webDAVMountPrefix + UUID().uuidString
        let target = parent + "/" + host
        guard mkdir(parent, 0o700) == 0 else { throw RemoteConnection.failure("remote_webdav_failed") }
        var mounted = false
        defer {
            if !mounted { _ = rmdir(target); _ = rmdir(parent) }
        }
        guard mkdir(target, 0o700) == 0 else { throw RemoteConnection.failure("remote_webdav_failed") }
        let began = ProcessInfo.processInfo.systemUptime
        do {
            let input = try user.flatMap { account in
                try password.map { try webDAVCredentialInput(user: account, password: $0, in: parent) }
            }
            defer { try? input?.close() }
            // The macOS WebDAV agent reads credentials from descriptor 0.
            // Use its standard trust store and suppress system fallback dialogs.
            let options = ["-s", "-S"] + (input == nil ? [] : ["-a0"])
            _ = try volumeCommand("/sbin/mount_webdav", options + [address.absoluteString, target], timeout: 30, input: input)
        } catch {
            let code = (error as NSError).code
            if ProcessInfo.processInfo.systemUptime - began >= 30 { throw RemoteConnection.failure("remote_webdav_timeout") }
            if code == Int(EACCES) || code == Int(EAUTH) { throw RemoteConnection.failure("remote_webdav_auth") }
            if code == Int(EBUSY) { throw RemoteConnection.failure("remote_webdav_already_mounted") }
            if code == Int(ECANCELED) { throw CancellationError() }
            throw RemoteConnection.failure("remote_webdav_failed")
        }
        guard let root = mountedFileSystems().first(where: { $0.type == "webdav" && $0.root.path == target })?.root else {
            throw RemoteConnection.failure("remote_webdav_failed")
        }
        mounted = true
        return root
    }

    private func webDAVCredentialInput(user: String, password: String, in parent: String) throws -> FileHandle {
        // The agent seeks to byte zero, so a pipe cannot carry this protocol.
        // Remove the private file's name before writing any credentials.
        var template = (parent + "/auth.XXXXXX").utf8CString
        let fd = template.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard fd >= 0 else { throw POSIXError(.EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard template.withUnsafeBufferPointer({ unlink($0.baseAddress!) }) == 0,
              fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else { throw POSIXError(.EIO) }
        // Length-prefixed UTF-8, followed by empty proxy credentials and
        // no supplied certificate exceptions.
        for field in [user, password, "", "", ""] {
            var length = UInt32(field.utf8.count).bigEndian
            try withUnsafeBytes(of: &length) { try handle.write(contentsOf: Data($0)) }
            if !field.isEmpty { try handle.write(contentsOf: Data(field.utf8)) }
        }
        try handle.seek(toOffset: 0)
        return handle
    }

    func chooseApplication(for url: URL, title: String, completion: @escaping (Bool, NSError?) -> Void) {
        guard applicationPanel == nil else { completion(false, nil); return }
        let panel = NSOpenPanel()
        applicationPanel = panel
        panel.title = title
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.begin { [weak self] response in
            self?.applicationPanel = nil
            guard response == .OK, let application = panel.url else { completion(false, nil); return }
            self?.openFile(url, application: application, completion: completion)
        }
    }
}
