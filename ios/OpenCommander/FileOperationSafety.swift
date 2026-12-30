import Foundation
import CoreFoundation
import CryptoKit
import Darwin

extension URL {
    /// Keep POSIX path bytes when creating or reopening transfer checkpoints.
    /// Foundation's string-based file URL initializers may decompose Unicode.
    static func nativeFileURL(_ path: String, isDirectory: Bool = false) -> URL {
        path.withCString { URL(fileURLWithFileSystemRepresentation: $0, isDirectory: isDirectory, relativeTo: nil) }
    }

    func appendingNativePath(_ component: String, isDirectory: Bool = false) -> URL {
        let parent = path
        return Self.nativeFileURL(parent + (parent.hasSuffix("/") ? "" : "/") + component, isDirectory: isDirectory)
    }
}

enum FileConfirmationSummary {
    static func name(_ value: String) -> String {
        let scalars = value.unicodeScalars
        let visible: String
        if scalars.count > 48 {
            visible = String(scalars.prefix(32)) + "…" + String(scalars.suffix(15))
        } else {
            visible = value
        }
        // A filename can contain line breaks or direction controls. Keep the
        // alert layout bounded and leave the selected item unchanged.
        return visible.unicodeScalars.map {
            CharacterSet.newlines.contains($0) || CharacterSet.controlCharacters.contains($0) ? " " : String($0)
        }.joined()
    }

    static func message<Item>(for items: [Item], name itemName: (Item) -> String) -> String {
        guard items.count > 1 else { return items.first.map { name(itemName($0)) } ?? "" }
        let examples = items.prefix(3).map { name(itemName($0)) }
        var lines = [L10n.get("delete_message", items.count), ""] + examples
        let remaining = items.count - examples.count
        if remaining > 0 { lines.append("… (+\(remaining))") }
        return lines.joined(separator: "\n")
    }
}

/// Immutable local read/write intent for an operation whose lifetime is
/// independent of the visible pane. Comparison only, never a replacement for
/// inode/content checks, security scopes or a filesystem write authorization.
struct CommanderLocalReservation: Equatable, Codable {
    private struct Access: Equatable, Codable { let path: String; let writing: Bool }
    private var accesses: [Access]
    private(set) var isValid: Bool
    private var awaitingResolution = false
    private enum CodingKeys: String, CodingKey { case accesses, isValid, awaitingResolution }
    private init(accesses: [Access], valid: Bool, pending: Bool = false) {
        self.accesses = accesses; isValid = valid; awaitingResolution = pending
    }
    /// Unknown legacy claims fail closed until their physical paths have been
    /// prepared in the background. This is a reservation, never I/O authority.
    static var unresolved: Self { .init(accesses: [], valid: false, pending: true) }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let entries = try values.decode([Access].self, forKey: .accesses)
        guard try values.decode(Bool.self, forKey: .isValid),
              try values.decodeIfPresent(Bool.self, forKey: .awaitingResolution) != true, entries.count <= 4096,
              entries.reduce(0, { $0 + $1.path.utf8.count }) <= 256 * 1024,
              entries.allSatisfy({ $0.path.hasPrefix("/") && !$0.path.contains("\0") &&
                  !$0.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) }) else {
            throw DecodingError.dataCorruptedError(forKey: .accesses, in: values, debugDescription: "Invalid saved reservation")
        }
        accesses = entries; isValid = true
    }
    func encode(to encoder: Encoder) throws {
        guard isValid, !awaitingResolution, accesses.count <= 4096,
              accesses.reduce(0, { $0 + $1.path.utf8.count }) <= 256 * 1024,
              accesses.allSatisfy({ $0.path.hasPrefix("/") && !$0.path.contains("\0") &&
                  !$0.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) }) else {
            throw EncodingError.invalidValue(self, .init(codingPath: encoder.codingPath, debugDescription: "Unprepared or excessive reservation"))
        }
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(accesses, forKey: .accesses); try values.encode(true, forKey: .isValid)
        try values.encode(false, forKey: .awaitingResolution)
    }
    init(reading: [URL] = [], writing: [URL] = []) {
        let all = reading + writing
        isValid = all.allSatisfy { $0.isFileURL && $0.path.hasPrefix("/") && !$0.path.contains("\0") }
        accesses = reading.flatMap { Self.paths($0).map { Access(path: $0, writing: false) } }
            + writing.flatMap { Self.paths($0).map { Access(path: $0, writing: true) } }
    }
    func including(reading: [URL] = [], writing: [URL] = []) -> Self {
        let extra = Self(reading: reading, writing: writing)
        var result = self
        result.isValid = isValid && extra.isValid
        result.accesses += extra.accesses
        return result
    }
    func merging(_ other: Self) -> Self {
        var result = self
        result.isValid = isValid && other.isValid
        result.awaitingResolution = awaitingResolution || other.awaitingResolution
        for access in other.accesses where !result.accesses.contains(access) { result.accesses.append(access) }
        return result
    }
    /// Only a freshly valid preparation may clear an unknown-path barrier.
    /// Retain every old path while doing so; an invalid execution claim itself
    /// still fails closed in acquire(), including for the same operation ID.
    func resolvingPending(with verified: Self) -> Self {
        var result = merging(verified)
        if awaitingResolution && verified.isValid {
            result.awaitingResolution = false; result.isValid = true
        }
        return result
    }
    func conflicts(reading: [URL] = [], writing: [URL] = []) -> Bool {
        conflicts(with: Self(reading: reading, writing: writing))
    }
    func conflicts(with other: Self) -> Bool {
        guard isValid, other.isValid else { return true }
        return accesses.contains { a in other.accesses.contains { b in
            (a.writing || b.writing) && (Self.related(a.path, b.path) || Self.related(Self.family(a.path), Self.family(b.path)))
        } }
    }
    func conflicts(where hasConflict: (String, Bool) -> Bool) -> Bool {
        !isValid || accesses.contains { hasConflict($0.path, $0.writing) }
    }
    /// Verify saved claims against their job without accessing the filesystem.
    /// A valid but unrelated path list must never protect the wrong namespace.
    func coversLexical(reading: [String] = [], writing: [String] = []) -> Bool {
        guard isValid else { return false }
        func covered(_ raw: String, write: Bool) -> Bool {
            guard raw.hasPrefix("/"), !raw.contains("\0") else { return false }
            let key = Self.normalized(URL(fileURLWithPath: raw, isDirectory: false).standardizedFileURL.path)
            return accesses.contains { $0.path == key && (!write || $0.writing) }
        }
        return reading.allSatisfy { covered($0, write: false) } && writing.allSatisfy { covered($0, write: true) }
    }
    static func normalized(_ raw: String) -> String {
        var path = raw
        for alias in ["/private/tmp", "/private/var", "/private/etc"] {
            if raw == alias || raw.hasPrefix(alias + "/") { path = String(raw.dropFirst("/private".count)); break }
        }
        return path.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .precomposedStringWithCanonicalMapping
    }
    private static func paths(_ url: URL) -> [String] {
        guard url.isFileURL else { return [] }
        // Retain the lexical spelling as well as the resolved parent: an
        // external symlink-parent change must not release either reservation.
        let physical = url.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(url.lastPathComponent).standardizedFileURL.path
        // Conservative equivalence also covers case-insensitive APFS/NTFS/SMB.
        return [url.standardizedFileURL.path, physical].map(normalized)
    }
    private static func family(_ path: String) -> String {
        path.replacingOccurrences(of: #"(?: \([0-9]+\))+(?=\.[^./]+$|$)"#, with: "", options: .regularExpression)
    }
    private static func related(_ a: String, _ b: String) -> Bool {
        a == b || a == "/" || b == "/" || a.hasPrefix(b + "/") || b.hasPrefix(a + "/")
    }
}


/// Atomic cross-queue ownership. A worker keeps its slot and immutable paths
/// until it has actually returned, even after Pause/Cancel was requested.
/// Callbacks only wake schedulers; they never run under the coordinator lock.
final class CommanderTransferCoordinator {
    enum Owner: Hashable { case local, cloud }
    struct Key: Hashable {
        let owner: Owner
        let id: UUID
        var presentationID: String { owner == .local ? id.uuidString : "cloud-" + id.uuidString }
    }
    struct Remote: Equatable {
        let namespace: String
        let components: [String]
        let writing: Bool
        private var keys: [String] {
            components.map { $0.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX")).precomposedStringWithCanonicalMapping }
        }
        func conflicts(_ other: Self) -> Bool {
            guard namespace == other.namespace, writing || other.writing else { return false }
            let a = keys, b = other.keys
            let count = min(a.count, b.count)
            return Array(a.prefix(count)) == Array(b.prefix(count))
        }
    }
    struct Claim: Equatable {
        let local: CommanderLocalReservation
        var remote: [Remote] = []
        func conflicts(_ other: Self) -> Bool {
            if local.conflicts(with: other.local) { return true }
            let namespaces = Dictionary(grouping: other.remote, by: \.namespace)
            return remote.contains { a in namespaces[a.namespace]?.contains { a.conflicts($0) } == true }
        }
        func resolvingPending(with verified: Self) -> Self {
            var result = merging(verified)
            result = .init(local: local.resolvingPending(with: verified.local), remote: result.remote)
            return result
        }
        func merging(_ other: Self) -> Self {
            var paths = remote
            for path in other.remote where !paths.contains(path) { paths.append(path) }
            return .init(local: local.merging(other.local), remote: paths)
        }
    }
    private let lock = NSLock()
    private let expected: Set<Owner>
    private var callbacks: [Owner: () -> Void] = [:]
    private var held: [Key: Claim] = [:]
    private var active: [Key: Claim] = [:]
    private var maximum: Int
    init(limit: Int, owners: Set<Owner> = [.local, .cloud]) {
        precondition((1...4).contains(limit) && !owners.isEmpty)
        maximum = limit; expected = owners
    }
    var limit: Int { lock.lock(); defer { lock.unlock() }; return maximum }
    var activeCount: Int { lock.lock(); defer { lock.unlock() }; return active.count }
    /// Register only after that queue has loaded its paused/failed claims. Both
    /// queues must be ready before either may start work after application launch.
    func register(_ owner: Owner, wake: @escaping () -> Void) {
        lock.lock(); precondition(expected.contains(owner) && callbacks[owner] == nil)
        callbacks[owner] = wake
        let notify = Set(callbacks.keys) == expected ? Array(callbacks.values) : []
        lock.unlock(); notify.forEach { $0() }
    }
    func unregister(_ owner: Owner) {
        lock.lock()
        callbacks.removeValue(forKey: owner)
        held = held.filter { $0.key.owner != owner }
        active = active.filter { $0.key.owner != owner }
        lock.unlock()
    }
    func setLimit(_ value: Int) {
        precondition((1...4).contains(value))
        lock.lock(); let changed = maximum != value; maximum = value
        let notify = changed ? Array(callbacks.values) : []
        lock.unlock(); notify.forEach { $0() }
    }
    /// Paused and failed jobs reserve paths without consuming active slots.
    /// Queued jobs do not reserve each other and cannot deadlock both schedulers.
    func publish(_ owner: Owner, claims: [UUID: Claim], queued: Set<UUID> = [],
                 preparedQueued: [UUID: Claim] = [:]) {
        lock.lock()
        let before = held.filter { $0.key.owner == owner }
        // A resumed checkpoint keeps its previous immutable paths until it
        // reacquires a worker. Retargeting a symlink parent cannot free them.
        held = held.filter { $0.key.owner != owner || queued.contains($0.key.id) }
        for (id, claim) in claims {
            let key = Key(owner: owner, id: id)
            held[key] = before[key]?.resolvingPending(with: claim) ?? claim
        }
        // A legacy paused reservation can resolve after Resume has put the
        // job back in the queue. Refine only an existing hold so new queued
        // jobs remain free to compete for a slot.
        for (id, claim) in preparedQueued where queued.contains(id) {
            let key = Key(owner: owner, id: id)
            if let previous = held[key], !previous.local.isValid, claim.local.isValid {
                held[key] = previous.resolvingPending(with: claim)
            }
        }
        let changed = before != held.filter { $0.key.owner == owner }
        let notify = changed ? Array(callbacks.values) : []
        lock.unlock(); notify.forEach { $0() }
    }
    func conflicts(_ key: Key, claim: Claim) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return occupied(key, claim: held[key]?.merging(claim) ?? claim)
    }
    /// Read-only diagnostics from the same immutable claims as admission.
    /// Return identities only; the UI resolves names from its current snapshot.
    func blockers(_ key: Key, claim: Claim) -> [Key] {
        lock.lock(); defer { lock.unlock() }
        let immutable = held[key]?.merging(claim) ?? claim
        return Set(active.filter { $0.key != key && immutable.conflicts($0.value) }.keys)
            .union(held.filter { $0.key != key && immutable.conflicts($0.value) }.keys)
            .sorted { $0.presentationID < $1.presentationID }
    }
    private func occupied(_ key: Key, claim: Claim) -> Bool {
        active.contains { $0.key != key && claim.conflicts($0.value) } ||
            held.contains { $0.key != key && claim.conflicts($0.value) }
    }
    func acquire(_ key: Key, claim: Claim) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let immutable = held[key]?.merging(claim) ?? claim
        guard Set(callbacks.keys) == expected, active[key] == nil, active.count < maximum,
              immutable.local.isValid, !occupied(key, claim: immutable) else { return false }
        active[key] = immutable; return true
    }
    /// Release only when the real worker has returned. A suspended checkpoint
    /// retains its reservation atomically with the release, with no race window.
    func release(_ key: Key, retaining claim: Claim? = nil) {
        lock.lock(); let worker = active.removeValue(forKey: key)
        let previous = held[key]
        held[key] = claim.map { (worker ?? previous)?.merging($0) ?? $0 }
        let notify = worker != nil || previous != held[key] ? Array(callbacks.values) : []
        lock.unlock(); notify.forEach { $0() }
    }
}

enum FilePathPresentation {
    static func path(for url: URL, documents: URL, virtualDocumentsRoot: Bool) -> String {
        guard virtualDocumentsRoot else { return url.path }
        // iOS may spell the same sandbox container through /var or /private/var.
        let root = documents.resolvingSymlinksInPath().path
        let resolved = url.resolvingSymlinksInPath().path
        if resolved == root { return "/Documents" }
        if resolved.hasPrefix(root + "/") { return "/Documents" + String(resolved.dropFirst(root.count)) }
        return url.path
    }
}

/// Hold for the entire application lifetime, before reading/writing a profile.
/// The lock file is never deleted: kernel ownership, not stale PID text, decides
/// whether an existing profile writer is alive.
final class CommanderProfileLease {
    enum Failure: Error, Equatable { case inUse, unavailable }
    private let descriptor: Int32
#if os(macOS) || targetEnvironment(macCatalyst)
    private var handoffPort: CFMessagePort?
#endif
    init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let path = directory.appendingPathComponent(".opencommander-profile.lock").path
        let fd = Darwin.open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.unavailable }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1 else { close(fd); throw Failure.unavailable }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let busy = errno == EWOULDBLOCK || errno == EAGAIN
            close(fd); throw busy ? Failure.inUse : Failure.unavailable
        }
        descriptor = fd
    }
    deinit {
#if os(macOS) || targetEnvironment(macCatalyst)
        if let handoffPort { CFMessagePortInvalidate(handoffPort) }
#endif
        _ = flock(descriptor, LOCK_UN); close(descriptor)
    }

#if os(macOS) || targetEnvironment(macCatalyst)
    private final class FolderReceiver {
        let receive: (String) -> Bool
        init(_ receive: @escaping (String) -> Bool) { self.receive = receive }
    }

    /// The owner advertises an unguessable local port in the private lock
    /// file. The port expires with the process; the kernel lease remains the
    /// only authority to open the profile for writes.
    func receiveFolders(_ receive: @escaping (String) -> Bool) {
        guard handoffPort == nil else { return }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & 0o077 == 0 else { return }
        let token = UUID().uuidString
        let receiver = FolderReceiver(receive)
        var context = CFMessagePortContext(version: 0, info: Unmanaged.passUnretained(receiver).toOpaque(),
            retain: nil, release: nil, copyDescription: nil)
        context.retain = { raw in
            guard let raw else { return nil }
            _ = Unmanaged<FolderReceiver>.fromOpaque(raw).retain()
            return raw
        }
        context.release = { raw in
            if let raw { Unmanaged<FolderReceiver>.fromOpaque(raw).release() }
        }
        var ignored = DarwinBoolean(false)
        guard let port = CFMessagePortCreateLocal(nil, Self.portName(token), { _, message, data, info in
            guard message == 1, let data, let info, CFDataGetLength(data) <= 8192,
                  let folder = String(data: data as Data, encoding: .utf8), folder.hasPrefix("/"),
                  !folder.contains("\0") else { return nil }
            let receiver = Unmanaged<FolderReceiver>.fromOpaque(info).takeUnretainedValue()
            let reply = Data([receiver.receive(folder) ? 1 : 0])
            return Unmanaged.passRetained(reply as CFData)
        }, &context, &ignored), !ignored.boolValue else { return }
        let bytes = Data(token.utf8)
        guard bytes.withUnsafeBytes({ pwrite(descriptor, $0.baseAddress, $0.count, 0) }) == bytes.count,
              ftruncate(descriptor, off_t(bytes.count)) == 0 else {
            CFMessagePortInvalidate(port)
            return
        }
        handoffPort = port
        CFMessagePortSetDispatchQueue(port, .main)
        withExtendedLifetime(receiver) {}
    }

    static func forwardFolder(_ url: URL, to directory: URL) -> Bool {
        let path = directory.appendingPathComponent(".opencommander-profile.lock").path
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0,
              info.st_uid == geteuid(), info.st_nlink == 1 else { return false }
        guard flock(fd, LOCK_SH | LOCK_NB) != 0, errno == EWOULDBLOCK || errno == EAGAIN else { return false }
        let payload = Data(url.path.utf8)
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              payload.count <= 8192 else { return false }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.75
        repeat {
            var bytes = [UInt8](repeating: 0, count: 36)
            if bytes.withUnsafeMutableBytes({ pread(fd, $0.baseAddress, $0.count, 0) }) == bytes.count,
               let token = String(bytes: bytes, encoding: .utf8), UUID(uuidString: token) != nil,
               let port = CFMessagePortCreateRemote(nil, portName(token)) {
                var reply: Unmanaged<CFData>?
                let result = CFMessagePortSendRequest(port, 1, payload as CFData, 0.5, 1.5,
                    CFRunLoopMode.defaultMode.rawValue, &reply)
                let data = reply?.takeRetainedValue()
                return result == kCFMessagePortSuccess && data.map { $0 as Data } == Data([1])
            }
            Thread.sleep(forTimeInterval: 0.025)
        } while ProcessInfo.processInfo.systemUptime < deadline
        return false
    }

    private static func portName(_ token: String) -> CFString {
        ("com.github.niklaus85.OpenCommander.Folder." + token) as CFString
    }
#endif
}

/// Classifies the complete underlying error chain; a provider wrapper must not
/// hide a full disk or a revoked grant. No localized-message matching.
enum MobileStorageIssue {
    static func key(for error: Error) -> String {
        var errors: [NSError] = []
        var current: NSError? = error as NSError
        while let item = current, errors.count < 12 {
            errors.append(item); current = item.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        if errors.contains(where: { ($0.domain == NSCocoaErrorDomain && $0.code == NSUserCancelledError) || ($0.domain == NSPOSIXErrorDomain && $0.code == Int(ECANCELED)) }) { return "history_error_cancelled" }
        if errors.contains(where: { ($0.domain == NSPOSIXErrorDomain && [Int(ENOSPC), Int(EDQUOT)].contains($0.code)) || ($0.domain == NSCocoaErrorDomain && $0.code == NSFileWriteOutOfSpaceError) }) { return "mobile_error_space" }
        if errors.contains(where: { ($0.domain == NSPOSIXErrorDomain && [Int(EACCES), Int(EPERM)].contains($0.code)) || ($0.domain == NSCocoaErrorDomain && [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains($0.code)) }) { return "mobile_error_permission" }
        if errors.contains(where: { ($0.domain == NSPOSIXErrorDomain && $0.code == Int(EROFS)) || ($0.domain == NSCocoaErrorDomain && $0.code == NSFileWriteVolumeReadOnlyError) }) { return "mobile_error_readonly" }
        if errors.contains(where: { ($0.domain == NSPOSIXErrorDomain && $0.code == Int(ENOENT)) || ($0.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains($0.code)) }) { return "mobile_error_missing" }
        if errors.contains(where: { $0.domain == NSURLErrorDomain }) { return "mobile_error_network" }
        return "mobile_error_provider"
    }
}

/// A remote cut or copy belongs to the specific write that placed its marker
/// on the pasteboard. Restoring the same marker later cannot renew that intent.
struct CommanderClipboardRevision {
    let changeCount: Int
    let marker: Data

    func matches(changeCount: Int, marker: Data?) -> Bool {
        self.changeCount == changeCount && self.marker == marker
    }
}

/// Pointer-time preflight only: no filesystem reads, symlink resolution or network
/// requests. The transfer engine must still perform authoritative validation.
enum CommanderDropPolicy {
    static func accepts(_ sources: [(url: URL, directory: Bool)], target: URL) -> Bool {
        guard !sources.isEmpty, target.isFileURL, sources.allSatisfy({ $0.url.isFileURL }) else { return false }
        let destination = target.standardizedFileURL.path
        let entries = sources.map { ($0.url.standardizedFileURL, $0.directory) }
        if entries.allSatisfy({ $0.0.deletingLastPathComponent().path == destination }) { return false }
        return !entries.contains { source, directory in
            directory && (source.path == destination || destination.hasPrefix(source.path == "/" ? "/" : source.path + "/"))
        }
    }
}

enum CommanderDuration {
    static func format(_ seconds: TimeInterval, german: Bool) -> String {
        guard seconds.isFinite else { return "—" }
        // Match Linux human_duration: truncate fractional seconds and retain
        // every smaller unit, rather than rounding 59m59s to "60.0 min".
        // Keep the day count as Double so even a corrupt huge finite timestamp
        // cannot trap on conversion to Int; all smaller components are bounded.
        let whole = floor(max(0, seconds))
        let days = floor(whole / 86400)
        let remainder = whole.truncatingRemainder(dividingBy: 86400)
        let hours = Int(remainder / 3600)
        let minutes = Int(remainder.truncatingRemainder(dividingBy: 3600) / 60)
        let seconds = Int(remainder.truncatingRemainder(dividingBy: 60))
        var parts = [String]()
        if days > 0 {
            let count = String(format: "%.0f", locale: Locale(identifier: "en_US_POSIX"), days)
            parts.append(count + " " + (german ? (days == 1 ? "Tag" : "Tage") : (days == 1 ? "day" : "days")))
        }
        if hours > 0 || days > 0 { parts.append("\(hours) h") }
        if minutes > 0 || hours > 0 || days > 0 { parts.append("\(minutes) min") }
        parts.append("\(seconds) s")
        return parts.joined(separator: " ")
    }
}

#if os(macOS) || targetEnvironment(macCatalyst)
/// Native system libarchive. Never delegate extraction to a shell or accept
/// archive-provided links, permissions, device nodes or destination paths.
enum CommanderNativeArchive {
    struct Member: Equatable {
        let path: String
        let size: Int64
        let directory: Bool
        let modified: Int64
    }
    static let extensions = [".zip", ".7z", ".rar", ".tar", ".tgz", ".tar.gz", ".tbz", ".tbz2", ".tar.bz2", ".txz", ".tar.xz", ".tar.zst"]
    static func supports(_ name: String) -> Bool { extensions.contains { name.lowercased().hasSuffix($0) } }
    static func typeLabel(_ name: String) -> String {
        let lower = name.lowercased()
        if let suffix = extensions.sorted(by: { $0.count > $1.count }).first(where: { lower.hasSuffix($0) }) {
            return L10n.get("file_type_archive") + "\n" + String(suffix.dropFirst()).uppercased()
        }
        return (name as NSString).pathExtension.uppercased()
    }

    /// libarchive on macOS otherwise tries to run a separately installed zstd
    /// program. Decode in-process into an exclusive private staging file instead.
    /// Header bytes, not the filename, decide whether decoding is necessary.
    static func decodedZstandard(_ source: URL, maximumBytes: UInt64 = SafeArchiveLimits.maximumBytes + 64 * 1024 * 1024,
                                checkCancellation: () throws -> Void = {}) throws -> URL? {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let header = try input.read(upToCount: 4) ?? Data()
        guard header.count == 4 else { return nil }
        let bytes = Array(header)
        let magic = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
        guard magic == 0xFD2FB528 || magic & 0xFFFFFFF0 == 0x184D2A50 else { return nil }
#if OPENCOMMANDER_ZSTD || targetEnvironment(macCatalyst)
        try checkCancellation()
        guard let context = oc_zstd_create() else { throw CocoaError(.fileReadUnknown) }
        defer { oc_zstd_free(context) }
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("OpenCommander-Zstd-" + UUID().uuidString + ".tar")
        let descriptor = Darwin.open(output.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var retained = false
        defer { try? handle.close(); if !retained { try? FileManager.default.removeItem(at: output) } }
        try input.seek(toOffset: 0)
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var total: UInt64 = 0, lastStatus: Int32 = 1
        let deadline = Date().addingTimeInterval(60)
        while true {
            try checkCancellation()
            guard Date() < deadline else { throw CocoaError(.userCancelled) }
            let compressed = try input.read(upToCount: 64 * 1024) ?? Data()
            if compressed.isEmpty {
                guard lastStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
                break
            }
            var position = 0, lastProduced = 0
            repeat {
                try checkCancellation()
                guard Date() < deadline else { throw CocoaError(.userCancelled) }
                var consumed = 0, produced = 0
                lastStatus = compressed.withUnsafeBytes { raw in
                    buffer.withUnsafeMutableBytes { out in
                        oc_zstd_step(context, raw.baseAddress!.advanced(by: position), raw.count - position,
                                     &consumed, out.baseAddress, out.count, &produced)
                    }
                }
                guard lastStatus >= 0 else { throw CocoaError(.fileReadCorruptFile) }
                if consumed == 0 && produced == 0 {
                    guard position == compressed.count else { throw CocoaError(.fileReadCorruptFile) }
                    break // Decoder needs the next input chunk.
                }
                guard UInt64(produced) <= maximumBytes - total else { throw CocoaError(.fileReadTooLarge) }
                if produced > 0 { try handle.write(contentsOf: Data(buffer.prefix(produced))); total += UInt64(produced) }
                position += consumed
                lastProduced = produced
                // Drain a full output buffer even when this input chunk ended.
            } while position < compressed.count || (lastProduced == buffer.count && lastStatus != 0)
        }
        try handle.close()
        retained = true
        return output
#else
        throw CocoaError(.featureUnsupported)
#endif
    }

    private final class Reader {
        private let library: UnsafeMutableRawPointer
        let archive: UnsafeMutableRawPointer
        let next: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> Int32
        let read: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int) -> Int
        let skip: @convention(c) (UnsafeMutableRawPointer?) -> Int32
        let pathname: @convention(c) (UnsafeMutableRawPointer?) -> UnsafePointer<CChar>?
        let filetype: @convention(c) (UnsafeMutableRawPointer?) -> UInt32
        let size: @convention(c) (UnsafeMutableRawPointer?) -> Int64
        let mtime: @convention(c) (UnsafeMutableRawPointer?) -> Int64
        let symlink: @convention(c) (UnsafeMutableRawPointer?) -> UnsafePointer<CChar>?
        let hardlink: @convention(c) (UnsafeMutableRawPointer?) -> UnsafePointer<CChar>?
        let encrypted: @convention(c) (UnsafeMutableRawPointer?) -> Int32
        let release: @convention(c) (UnsafeMutableRawPointer?) -> Int32
        private let decoded: URL?
        init(_ source: URL, zipOnly: Bool = false, checkCancellation: () throws -> Void = {}) throws {
            let decoded = try zipOnly ? nil : CommanderNativeArchive.decodedZstandard(source, checkCancellation: checkCancellation)
            self.decoded = decoded
            var retained = false
            defer { if !retained, let decoded { try? FileManager.default.removeItem(at: decoded) } }
            guard let library = dlopen("/usr/lib/libarchive.dylib", RTLD_NOW | RTLD_LOCAL) else { throw CocoaError(.featureUnsupported) }
            func symbol<T>(_ name: String, _: T.Type) throws -> T {
                guard let address = dlsym(library, name) else { throw CocoaError(.featureUnsupported) }
                return unsafeBitCast(address, to: T.self)
            }
            do {
                let create = try symbol("archive_read_new", (@convention(c) () -> UnsafeMutableRawPointer?).self)
                release = try symbol("archive_read_free", (@convention(c) (UnsafeMutableRawPointer?) -> Int32).self)
                next = try symbol("archive_read_next_header", (@convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> Int32).self)
                read = try symbol("archive_read_data", (@convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int) -> Int).self)
                skip = try symbol("archive_read_data_skip", (@convention(c) (UnsafeMutableRawPointer?) -> Int32).self)
                pathname = try symbol("archive_entry_pathname_utf8", (@convention(c) (UnsafeMutableRawPointer?) -> UnsafePointer<CChar>?).self)
                filetype = try symbol("archive_entry_filetype", (@convention(c) (UnsafeMutableRawPointer?) -> UInt32).self)
                size = try symbol("archive_entry_size", (@convention(c) (UnsafeMutableRawPointer?) -> Int64).self)
                mtime = try symbol("archive_entry_mtime", (@convention(c) (UnsafeMutableRawPointer?) -> Int64).self)
                symlink = try symbol("archive_entry_symlink", (@convention(c) (UnsafeMutableRawPointer?) -> UnsafePointer<CChar>?).self)
                hardlink = try symbol("archive_entry_hardlink", (@convention(c) (UnsafeMutableRawPointer?) -> UnsafePointer<CChar>?).self)
                encrypted = try symbol("archive_entry_is_encrypted", (@convention(c) (UnsafeMutableRawPointer?) -> Int32).self)
                let formats = try symbol(zipOnly ? "archive_read_support_format_zip" : "archive_read_support_format_all",
                                         (@convention(c) (UnsafeMutableRawPointer?) -> Int32).self)
                let open = try symbol("archive_read_open_filename", (@convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, Int) -> Int32).self)
                let builtinFilters = try (zipOnly ? ["none"] : ["none", "gzip", "bzip2", "xz", "lzma"]).map { filter in
                    try symbol("archive_read_support_filter_" + filter, (@convention(c) (UnsafeMutableRawPointer?) -> Int32).self)
                }
                guard let archive = create() else { throw CocoaError(.fileReadUnknown) }
                // Register only built-in filters, never libarchive's external
                // program fallbacks (zstd/lzop/etc.).
                let filtersOK = builtinFilters.allSatisfy { $0(archive) == 0 }
                guard filtersOK, formats(archive) == 0,
                      (decoded ?? source).path.withCString({ open(archive, $0, 64 * 1024) }) == 0 else {
                    _ = release(archive); throw CocoaError(.fileReadCorruptFile, userInfo: [NSDebugDescriptionErrorKey: "native archive reader initialization"])
                }
                self.archive = archive; self.library = library
                retained = true
            } catch { dlclose(library); throw error }
        }
        deinit { _ = release(archive); dlclose(library); if let decoded { try? FileManager.default.removeItem(at: decoded) } }
        func member(_ entry: UnsafeMutableRawPointer) throws -> Member? {
            guard let pointer = pathname(entry), var path = String(validatingUTF8: pointer) else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSDebugDescriptionErrorKey: "native archive UTF-8 pathname unavailable"]) }
            let directory = filetype(entry) == UInt32(S_IFDIR)
            guard [UInt32(S_IFREG), UInt32(S_IFDIR)].contains(filetype(entry)),
                  symlink(entry) == nil, hardlink(entry) == nil, encrypted(entry) == 0, size(entry) >= 0,
                  !directory || size(entry) == 0 else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSDebugDescriptionErrorKey: "native archive unsupported member metadata: type=\(filetype(entry)), size=\(size(entry)), encrypted=\(encrypted(entry))"])
            }
            if directory && [".", "./"].contains(path) { return nil }
            while path.hasPrefix("./") { path.removeFirst(2) }
            if directory && !path.hasSuffix("/") { path += "/" }
            let seconds = mtime(entry)
            return Member(path: path, size: directory ? 0 : size(entry), directory: directory,
                modified: seconds >= 0 && seconds <= Int64.max / 1000 ? seconds * 1000 : 0)
        }
    }
    static func members(_ source: URL, checkCancellation: () throws -> Void = {}) throws -> [Member] {
        try scan(source, checkCancellation: checkCancellation) { _ in }
    }
    /// Compare names and uncompressed bytes, independent of ZIP header dates,
    /// compression ratios and entry order. Never extract the provider archive.
    static func zipContentProof(_ source: URL, maximumBytes: UInt64,
                                checkCancellation: () throws -> Void) throws -> [Data: Data] {
        let reader = try Reader(source, zipOnly: true, checkCancellation: checkCancellation)
        var proof: [Data: Data] = [:], limits = SafeArchiveLimits(), total: UInt64 = 0
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            try checkCancellation()
            var entry: UnsafeMutableRawPointer?
            let status = reader.next(reader.archive, &entry)
            if status == 1 { break }
            guard status == 0, let entry, let member = try reader.member(entry),
                  let rawPath = reader.pathname(entry), let name = String(validatingUTF8: rawPath),
                  UInt64(member.size) <= maximumBytes - total else { throw CocoaError(.fileReadCorruptFile) }
            try limits.include(path: name, size: UInt64(member.size), symbolicLink: false)
            var digest = SHA256(), bytes: UInt64 = 0
            digest.update(data: Data([member.directory ? 1 : 0]))
            while true {
                try checkCancellation()
                let count = buffer.withUnsafeMutableBytes { reader.read(reader.archive, $0.baseAddress, $0.count) }
                guard count >= 0, UInt64(count) <= UInt64(member.size) - bytes else { throw CocoaError(.fileReadCorruptFile) }
                if count == 0 { break }
                digest.update(data: Data(buffer.prefix(count))); bytes += UInt64(count)
            }
            guard bytes == UInt64(member.size) else { throw CocoaError(.fileReadCorruptFile) }
            proof[Data(name.utf8)] = Data(digest.finalize())
            total += bytes
        }
        guard !proof.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return proof
    }
    private static func scan(_ source: URL, checkCancellation: () throws -> Void,
                             validateMember: (Member) throws -> Void) throws -> [Member] {
        let reader = try Reader(source, checkCancellation: checkCancellation)
        var result: [Member] = [], limits = SafeArchiveLimits()
        while true {
            try checkCancellation()
            var entry: UnsafeMutableRawPointer?
            let status = reader.next(reader.archive, &entry)
            if status == 1 { break }
            guard status == 0, let entry else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSDebugDescriptionErrorKey: "native archive listing header \(status)"]) }
            if let member = try reader.member(entry) {
                try limits.include(path: member.path, size: UInt64(member.size), symbolicLink: false)
                try validateMember(member)
                result.append(member)
            }
            guard reader.skip(reader.archive) == 0 else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSDebugDescriptionErrorKey: "native archive listing skip"]) }
        }
        return result
    }
    /// Output must be a new directory. Failed/cancelled extraction removes only
    /// this newly created staging directory, never an existing destination.
    static func extract(_ source: URL, prefixes: [String] = [], to destination: URL,
                        maximumBytes: UInt64 = SafeArchiveLimits.maximumBytes,
                        checkCancellation: () throws -> Void = {}, progress: (Int, Int) -> Void = { _, _ in }) throws {
        var selected: [Member] = [], selectedBytes: UInt64 = 0
        let all = try scan(source, checkCancellation: checkCancellation) { member in
            guard prefixes.isEmpty || prefixes.contains(where: { member.path == $0 || member.path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }) else { return }
            let size = UInt64(member.size)
            // Check before libarchive skips the member's data. Compressed
            // formats can decompress the whole member even when skipping it.
            guard size <= maximumBytes - selectedBytes else { throw CocoaError(.fileReadTooLarge) }
            selectedBytes += size
            selected.append(member)
        }
        guard !all.isEmpty else { throw CommanderArchiveFailure.empty }
        guard !selected.isEmpty else { throw CocoaError(.fileReadNoSuchFile) }
        let fm = FileManager.default
        guard !SafeFileOperations.exists(destination) else { throw SafeFileOperations.conflict(destination) }
        try fm.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let reader = try Reader(source, checkCancellation: checkCancellation)
            let expected = Dictionary(uniqueKeysWithValues: all.map { ($0.path, $0) })
            var seen = Set<String>(), completed = 0, total: UInt64 = 0
            let wanted = Set(selected.map(\.path))
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                try checkCancellation()
                var entry: UnsafeMutableRawPointer?
                let status = reader.next(reader.archive, &entry)
                if status == 1 { break }
                guard status == 0, let entry else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSDebugDescriptionErrorKey: "archive extraction header status \(status)"]) }
                guard let member = try reader.member(entry) else { continue }
                guard expected[member.path] == member, seen.insert(member.path).inserted else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSDebugDescriptionErrorKey: "archive extraction changed or duplicate member"]) }
                if !wanted.contains(member.path) {
                    guard reader.skip(reader.archive) == 0 else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSDebugDescriptionErrorKey: "native archive extraction skip"]) }; continue
                }
                let output = try SafeArchiveLimits.outputURL(for: member.path, in: destination)
                if member.directory {
                    try fm.createDirectory(at: output, withIntermediateDirectories: true)
                } else {
                    try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let descriptor = Darwin.open(output.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
                    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                    defer { try? handle.close() }
                    var written: UInt64 = 0
                    while true {
                        try checkCancellation()
                        let count = buffer.withUnsafeMutableBytes { reader.read(reader.archive, $0.baseAddress, $0.count) }
                        guard count >= 0 else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSDebugDescriptionErrorKey: "archive extraction data read failed"]) }
                        if count == 0 { break }
                        guard UInt64(count) <= UInt64(member.size) - written, UInt64(count) <= maximumBytes - total else { throw CocoaError(.fileReadTooLarge) }
                        try handle.write(contentsOf: Data(buffer.prefix(count)))
                        written += UInt64(count); total += UInt64(count)
                    }
                    guard written == UInt64(member.size) else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSDebugDescriptionErrorKey: "archive extraction declared-size mismatch"]) }
                    try handle.synchronize()
                    if member.modified > 0 { try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(member.modified) / 1000)], ofItemAtPath: output.path) }
                }
                completed += 1; progress(completed, selected.count)
            }
            guard seen == Set(expected.keys), completed == selected.count else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSDebugDescriptionErrorKey: "archive extraction incomplete member set"]) }
            try checkCancellation()
        } catch { try? fm.removeItem(at: destination); throw error }
    }
}
#endif

/// Content proof and logical references only, never credentials/download URLs.
/// Item paths let non-Graph clients restore their ID registry after restart.
/// A persisted parent grant never authorizes following a moved bookmark to a
/// different source location. Keep both the original path and parent identity.
struct CommanderLocalMoveAccess: Codable, Equatable {
    struct Token: Codable, Equatable {
        var bookmark: Data?
        var scoped: Bool
    }
    struct Transport {
        var create: (URL) throws -> Token
        var resolve: (Token) throws -> URL
        var start: (URL) -> Bool = { $0.startAccessingSecurityScopedResource() }
        var stop: (URL) -> Void = { $0.stopAccessingSecurityScopedResource() }
        static var system: Self {
            .init(create: { url in
#if targetEnvironment(macCatalyst)
                guard let bridge = DesktopBridge.shared else { throw CocoaError(.fileReadNoPermission) }
                return try JSONDecoder().decode(Token.self, from: bridge.makeLocalAccessBookmark(url))
#elseif os(macOS)
                if let data = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) { return Token(bookmark: data, scoped: true) }
                return Token(bookmark: try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil), scoped: false)
#else
                return Token(bookmark: try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil), scoped: false)
#endif
            }, resolve: { token in
                guard let data = token.bookmark else { throw CocoaError(.fileReadNoPermission) }
#if targetEnvironment(macCatalyst)
                guard let bridge = DesktopBridge.shared else { throw CocoaError(.fileReadNoPermission) }
                return try bridge.resolveLocalAccessBookmark(data, scoped: token.scoped)
#elseif os(macOS)
                var stale = false
                var options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
                if token.scoped { options.insert(.withSecurityScope) }
                return try URL(resolvingBookmarkData: data, options: options, relativeTo: nil, bookmarkDataIsStale: &stale)
#else
                var stale = false
                return try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
#endif
            })
        }
    }
    final class Lease {
        private let url: URL
        private let stop: (URL) -> Void
        private var started: Bool
        fileprivate init(_ url: URL, transport: Transport) {
            self.url = url; stop = transport.stop; started = transport.start(url)
        }
        func close() { if started { started = false; stop(url) } }
        deinit { close() }
    }
    let parent: String
    let physical: String
    let device: UInt64
    let inode: UInt64
    let token: Token
    private static func changed() -> NSError {
        NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "remote_changed"])
    }
    static func spelling(_ path: String) -> String {
        for prefix in ["/private/tmp", "/private/var", "/private/etc"] where path == prefix || path.hasPrefix(prefix + "/") { return String(path.dropFirst("/private".count)) }
        return path
    }
    static func fingerprint(_ original: URL, rootName: String? = nil,
                            progress: (@Sendable (Int64) -> Void)? = nil) async throws -> Data {
        try Task.checkCancellation()
        let worker = Task.detached {
            try SafeFileOperations.snapshot(original, rootName: rootName, progress: progress,
                checkCancellation: { try Task.checkCancellation() })
        }
        return try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
    }
    static func retain(_ original: URL, at recovery: URL, fingerprint: Data,
                       parentDevice: UInt64, parentInode: UInt64,
                       checkpoint: (@Sendable () throws -> Void)? = nil) async throws {
        try Task.checkCancellation()
        let worker = Task.detached {
            let sourceParent = original.deletingLastPathComponent(), targetParent = recovery.deletingLastPathComponent()
            guard original.isFileURL, recovery.isFileURL, fingerprint.count == 32,
                  original != recovery, parentInode != 0,
                  [original.lastPathComponent, recovery.lastPathComponent].allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && !$0.contains("\0") }) else { throw changed() }
            let descriptor = Darwin.open(sourceParent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { Darwin.close(descriptor) }
            var held = stat()
            guard fstat(descriptor, &held) == 0, UInt64(truncatingIfNeeded: held.st_dev) == parentDevice,
                  UInt64(held.st_ino) == parentInode else { throw changed() }
            func checkParent(_ url: URL) throws {
                let value = try identity(url)
                guard value.1 == parentDevice, value.2 == parentInode else { throw changed() }
            }
            try checkParent(sourceParent); try checkParent(targetParent)
            guard try SafeFileOperations.snapshot(original, checkCancellation: { try Task.checkCancellation() }) == fingerprint else { throw changed() }
            try Task.checkCancellation(); try checkpoint?()
            guard renameatx_np(descriptor, original.lastPathComponent, descriptor, recovery.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            do {
                try checkParent(sourceParent); try checkParent(targetParent)
                guard try SafeFileOperations.snapshot(recovery, rootName: original.lastPathComponent,
                    checkCancellation: { try Task.checkCancellation() }) == fingerprint else { throw changed() }
                try checkParent(sourceParent); try checkParent(targetParent)
                guard fsync(descriptor) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            } catch {
                // Never overwrite a newly created original while restoring a
                // changed source. If rollback cannot publish, recovery stays.
                _ = renameatx_np(descriptor, recovery.lastPathComponent, descriptor, original.lastPathComponent, UInt32(RENAME_EXCL))
                _ = fsync(descriptor)
                throw error
            }
        }
        try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
    }
    static func flushRetentionParent(_ original: URL, recovery: URL, device: UInt64, inode: UInt64) async throws {
        let worker = Task.detached {
            try Task.checkCancellation()
            let parent = original.deletingLastPathComponent(), retainedParent = recovery.deletingLastPathComponent()
            let descriptor = Darwin.open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { Darwin.close(descriptor) }
            var held = stat()
            guard fstat(descriptor, &held) == 0, UInt64(truncatingIfNeeded: held.st_dev) == device, UInt64(held.st_ino) == inode else { throw changed() }
            for url in [parent, retainedParent] {
                let value = try identity(url)
                guard value.1 == device, value.2 == inode else { throw changed() }
            }
            guard fsync(descriptor) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            try Task.checkCancellation()
        }
        try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
    }
    private static func identity(_ url: URL) throws -> (String, UInt64, UInt64) {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        var held = stat()
        guard fstat(descriptor, &held) == 0, held.st_mode & S_IFMT == S_IFDIR else { throw changed() }
        guard let resolved = realpath(url.path, nil) else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { free(resolved) }
        var info = stat()
        guard stat(url.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var physical = stat()
        guard stat(resolved, &physical) == 0,
              info.st_mode & S_IFMT == S_IFDIR, info.st_dev == held.st_dev, info.st_ino == held.st_ino,
              physical.st_dev == held.st_dev, physical.st_ino == held.st_ino else { throw changed() }
        return (String(cString: resolved), UInt64(truncatingIfNeeded: info.st_dev), UInt64(info.st_ino))
    }
    func validate(for original: URL) throws {
        guard original.isFileURL, original.path != "/", original.path.utf8.count <= 8192, !original.path.contains("\0"), !original.path.split(separator: "/").contains(".."),
              [parent, physical].allSatisfy({ $0.hasPrefix("/") && $0 != "/" && $0.utf8.count <= 8192 && !$0.contains("\0") && !$0.split(separator: "/").contains("..") }),
              [Self.spelling(parent), Self.spelling(physical)].contains(Self.spelling(original.deletingLastPathComponent().path)), inode != 0,
              token.bookmark.map({ !$0.isEmpty && $0.count <= 1024 * 1024 }) != false,
              token.bookmark != nil || !token.scoped else { throw Self.changed() }
    }
    static func capture(_ original: URL, transport: Transport = .system) throws -> Self {
        let parent = original.deletingLastPathComponent()
        guard original.isFileURL, original.path != "/", original.path.utf8.count <= 8192, !original.path.contains("\0"),
              !original.path.split(separator: "/").contains(".."), parent.path != "/" else { throw changed() }
        let before = try identity(parent)
        let token = try transport.create(parent)
        let after = try identity(parent)
        guard before == after else { throw changed() }
        let value = Self(parent: parent.path, physical: before.0, device: before.1, inode: before.2, token: token)
        try value.validate(for: original); return value
    }
    func open(for original: URL, transport: Transport = .system) throws -> Lease {
        try validate(for: original)
        let url: URL
        if token.bookmark != nil {
            do { url = try transport.resolve(token) }
            catch { throw CocoaError(.fileReadNoPermission) }
        } else { url = URL(fileURLWithPath: parent, isDirectory: true) }
        guard url.isFileURL else { throw Self.changed() }
        let lease = Lease(url, transport: transport)
        do {
            let resolved = try Self.identity(url), requested = try Self.identity(original.deletingLastPathComponent())
            guard resolved == requested, resolved.0 == physical, resolved.1 == device, resolved.2 == inode else { throw Self.changed() }
            return lease
        } catch { lease.close(); throw error }
    }
}

enum CloudTreeUploadNames {
    static let legacyDirectoryPrefix = ".OpenCommander-Tree-Files-"
    static func legacyRootName(_ tree: UUID) -> String {
        ".OpenCommander-Tree-" + tree.uuidString
    }
    static func directoryPrefix(_ tree: UUID) -> String {
        ".OpenCommander-Tree-Directory-" + tree.uuidString + "-"
    }
    static func leafPrefix(_ tree: UUID) -> String {
        ".OpenCommander-Tree-Leaf-" + tree.uuidString + "-"
    }
    static func temporaryPrefix(_ tree: UUID) -> String {
        ".OpenCommander-Tree-Upload-" + tree.uuidString + "-"
    }
    static func matches(_ name: String, prefix: String) -> Bool {
        guard name.hasPrefix(prefix) else { return false }
        let suffix = String(name.dropFirst(prefix.count))
        return UUID(uuidString: suffix)?.uuidString == suffix
    }
    static func isArtifact(_ name: String, tree: UUID) -> Bool {
        matches(name, prefix: temporaryPrefix(tree)) || matches(name, prefix: leafPrefix(tree)) ||
            matches(name, prefix: directoryPrefix(tree)) || name == legacyRootName(tree)
    }
}

struct CloudUndoPayload: Codable, Equatable {
    struct ProviderReplacementProof: Codable, Equatable {
        var version = 1
        let previous: ProviderSourceProof
        let nonce: UUID
        var retiredName: String { ".OpenCommander-Undo-" + nonce.uuidString }
    }
    struct NativeReplacementProof: Codable, Equatable {
        var version = 1
        let id: String
        let rootVersion: String
        let drive: String
        let childVersionsSHA256: Data
    }
    struct FolderRetirement: Codable, Equatable {
        var version = 1
        let nonce: UUID
        let rootVersion: String
        let drive: String
        let childVersionsSHA256: Data
        var name: String { ".OpenCommander-Undo-" + nonce.uuidString }
        static func childDigest(_ versions: [String: String], root: String) throws -> Data {
            let children = versions.filter { $0.key != root }
            return Data(SHA256.hash(data: try JSONSerialization.data(withJSONObject: children, options: .sortedKeys)))
        }
    }
    struct NativeSourceProof: Codable, Equatable {
        var version = 1
        let id: String
        let rootVersion: String
        let drive: String
        let childVersionsSHA256: Data
    }
    struct ProviderSourceProof: Codable, Equatable {
        var version = 1
        let provider: String
        let id: String
        let rootVersion: String
        let namespace: String
        let parentID: String
        let entryID: String
        let childVersionsSHA256: Data
    }
    struct NativeAtomicMoveProof: Codable, Equatable {
        var version = 1
        let nonce: UUID
        let drive: String
        var isDirectory: Bool? = nil
    }
    struct Object: Codable, Equatable {
        let id: String
        let name: String
        let path: String?
        let parent: String?
        let parentPath: String?
        let content: [String: String]
        // Only a verified new native folder carries this persistent recovery
        // intent. Legacy records never acquire authority from matching bytes.
        var folderRetirement: FolderRetirement? = nil
        var sourceIdentity: NativeSourceProof? = nil
        var providerSourceIdentity: ProviderSourceProof? = nil
        var providerDirectoryIdentity: ProviderSourceProof? = nil
        // Only a publisher-proven created tree may carry a repeatable Undo name.
        var providerRetirement: UUID? = nil
        // Stable provider object ID; the path-backed logical id above is not
        // ownership after a fresh process or a same-name replacement.
        var providerID: String? = nil
    }
    struct SourceRestore: Codable, Equatable {
        let endpoint: String
        let account: String
        let recovery: Object
        let name: String
        let parent: String?
        let parentPath: String?
        var googleNativeUndo: Data? = nil
    }
    struct LocalSourceRestore: Codable, Equatable {
        let original: String
        let recovery: String
        let parentDevice: UInt64
        let parentInode: UInt64
        var access: CommanderLocalMoveAccess? = nil
    }
    let endpoint: String
    let account: String
    let kind: String
    let current: Object
    var previous: Object? = nil
    var nativeReplacement: NativeReplacementProof? = nil
    var providerReplacement: ProviderReplacementProof? = nil
    var nativeAtomicMove: NativeAtomicMoveProof? = nil
    var originalName: String? = nil
    var originalParent: String? = nil
    var originalParentPath: String? = nil
    var sourceRestore: SourceRestore? = nil
    var localSourceRestore: LocalSourceRestore? = nil
    var localCopyUndo: Data? = nil
    var googleNativeDocumentRevision: Data? = nil
    var googleDirectorySignature: Data? = nil
    var googleDisplacedDirectory: [CloudUndoPayload]? = nil
    var dropboxRelocationOriginalParentID: String? = nil
    var providerRelocationOriginalParentID: String? = nil
    var relocationOriginalParentID: String? { providerRelocationOriginalParentID ?? dropboxRelocationOriginalParentID }
    // Informational only: these ambiguous upload artifacts are retained and
    // are NEVER recursively removed or adopted by Undo.
    var retainedUploadPaths: [String]? = nil
    func validate() throws {
        func bounded(_ text: String?, limit: Int = 8192) -> Bool { text == nil || (text!.utf8.count <= limit && !text!.contains("\0")) }
        func name(_ text: String) -> Bool { !text.isEmpty && text != "." && text != ".." && !text.contains("/") && !text.contains("\0") }
        if kind == "googleNativeRename" || googleNativeDocumentRevision != nil || googleDirectorySignature != nil || googleDisplacedDirectory != nil {
            let parentMove = originalParent != nil && originalParentPath != nil
            guard kind == "googleNativeRename", let revision = googleNativeDocumentRevision, (1...8192).contains(revision.count),
                  !endpoint.isEmpty, bounded(endpoint, limit: 512), !account.isEmpty, bounded(account, limit: 1024),
                  !current.id.isEmpty, bounded(current.id), let providerID = current.providerID, !providerID.isEmpty,
                  bounded(providerID, limit: 256), name(current.name), let path = current.path, path.hasPrefix("/"),
                  bounded(path, limit: 4096), (path as NSString).lastPathComponent == current.name,
                  path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ name(String($0)) }),
                  let originalName, name(originalName), (originalName != current.name || parentMove), bounded(originalName, limit: 1024),
                  googleDirectorySignature.map({ $0.count == 32 }) != false,
                  current.content.isEmpty, current.parent == nil, current.parentPath == nil,
                  current.folderRetirement == nil, current.sourceIdentity == nil, current.providerSourceIdentity == nil,
                  current.providerDirectoryIdentity == nil, current.providerRetirement == nil,
                  previous == nil, nativeReplacement == nil, providerReplacement == nil, nativeAtomicMove == nil,
                  (originalParent == nil && originalParentPath == nil) ||
                    (parentMove && originalParent?.isEmpty == false && bounded(originalParent, limit: 256) &&
                     bounded(originalParentPath, limit: 4096) && originalParentPath.map({ parent in
                        parent == "/" || (parent.hasPrefix("/") &&
                            parent.dropFirst().split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ name(String($0)) }))
                     }) == true && originalParentPath != (path as NSString).deletingLastPathComponent),
                  sourceRestore == nil, localSourceRestore == nil,
                  localCopyUndo == nil, retainedUploadPaths == nil, relocationOriginalParentID == nil else {
                throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"])
            }
            if let displaced = googleDisplacedDirectory {
                guard displaced.count == 1, let old = displaced.first, old.googleDisplacedDirectory == nil,
                      parentMove, googleDirectorySignature != nil, old.googleDirectorySignature != nil,
                      old.endpoint == endpoint, old.account == account, old.current.providerID != providerID,
                      old.originalParent == nil, old.originalName == current.name,
                      let oldPath = old.current.path,
                      (oldPath as NSString).deletingLastPathComponent == (path as NSString).deletingLastPathComponent,
                      old.current.name.hasPrefix(".OpenCommander-Recovery-"),
                      UUID(uuidString: String(old.current.name.dropFirst(".OpenCommander-Recovery-".count))) != nil else {
                    throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"])
                }
                try old.validate()
            }
            return
        }
        let contentSource = sourceRestore?.googleNativeUndo == nil ? sourceRestore?.recovery : nil
        let objects = [current] + [previous, contentSource].compactMap { $0 }
        for object in objects {
            if let providerID = object.providerID {
                guard !providerID.isEmpty, bounded(providerID), object.sourceIdentity == nil, object.folderRetirement == nil,
                      object.providerSourceIdentity.map({ $0.id == providerID }) != false else {
                    throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"])
                }
            }
            if let proof = object.providerSourceIdentity {
                guard proof.version == 1, ["drive", "onedrive", "dropbox"].contains(proof.provider),
                      [proof.id, proof.rootVersion, proof.namespace, proof.parentID, proof.entryID].allSatisfy({ !$0.isEmpty && bounded($0) }),
                      proof.childVersionsSHA256.count == 32, object.sourceIdentity == nil, object.folderRetirement == nil else {
                    throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"])
                }
            }
            if let proof = object.providerDirectoryIdentity {
                guard proof.version == 1, ["drive", "onedrive", "dropbox"].contains(proof.provider),
                      [proof.id, proof.rootVersion, proof.namespace, proof.parentID, proof.entryID].allSatisfy({ !$0.isEmpty && bounded($0) }),
                      proof.childVersionsSHA256.count == 32, object.providerID == proof.id, object.content[""] == "directory",
                      object.sourceIdentity == nil, object.providerSourceIdentity == nil, object.folderRetirement == nil else {
                    throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"])
                }
            }
            if let proof = object.sourceIdentity {
                guard proof.version == 1, proof.id == object.id, !proof.id.isEmpty, bounded(proof.id),
                      !proof.rootVersion.isEmpty, bounded(proof.rootVersion), !proof.drive.isEmpty, bounded(proof.drive),
                      proof.childVersionsSHA256.count == 32, object.parent?.isEmpty == false, object.folderRetirement == nil else {
                    throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"])
                }
            }
            if let proof = object.folderRetirement {
                guard proof.version == 1, !proof.rootVersion.isEmpty, bounded(proof.rootVersion),
                      !proof.drive.isEmpty, bounded(proof.drive), proof.childVersionsSHA256.count == 32,
                      object.content[""] == "directory", object.parent?.isEmpty == false else {
                    throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"])
                }
            }
        }
        guard previous?.sourceIdentity == nil,
              current.sourceIdentity == nil || kind == "downloadMove",
              sourceRestore?.recovery.sourceIdentity == nil || kind == "crossMove",
              previous?.providerSourceIdentity == nil,
              current.providerSourceIdentity == nil || kind == "downloadMove" ||
                (kind == "relocate" && relocationOriginalParentID != nil),
              sourceRestore?.recovery.providerSourceIdentity == nil || kind == "crossMove" else {
            throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"])
        }
        if let parentID = relocationOriginalParentID {
            guard kind == "relocate", let proof = current.providerSourceIdentity, ["drive", "dropbox"].contains(proof.provider),
                  dropboxRelocationOriginalParentID == nil ||
                    (providerRelocationOriginalParentID == nil && proof.provider == "dropbox"),
                  current.providerID == proof.id, !parentID.isEmpty, bounded(parentID), parentID != proof.parentID,
                  let path = originalParentPath, path.hasPrefix("/"), bounded(path, limit: 4096), !path.contains("\0"),
                  path == "/" || path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
                      .allSatisfy({ name(String($0)) }) else {
                throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"])
            }
        }
        guard previous?.providerDirectoryIdentity == nil, sourceRestore?.recovery.providerDirectoryIdentity == nil,
              current.providerDirectoryIdentity == nil || (["remove", "localMove", "crossMove"].contains(kind) && previous == nil && nativeReplacement == nil && providerReplacement == nil) || (["replacement", "localMove", "crossMove"].contains(kind) && previous != nil && providerReplacement != nil && nativeReplacement == nil) else {
            throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"])
        }
        guard previous?.providerRetirement == nil, sourceRestore?.recovery.providerRetirement == nil,
              current.providerRetirement == nil || current.providerDirectoryIdentity != nil else {
            throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"])
        }
        if let paths = retainedUploadPaths {
            guard ["remove", "replacement", "localMove", "crossMove"].contains(kind), current.providerDirectoryIdentity != nil, !paths.isEmpty, paths.count <= 32,
                  Set(paths).count == paths.count, paths.allSatisfy({ path in
                      let name = (path as NSString).lastPathComponent
                      let legacy = name.hasPrefix(CloudTreeUploadNames.legacyDirectoryPrefix) &&
                          UUID(uuidString: String(name.dropFirst(CloudTreeUploadNames.legacyDirectoryPrefix.count))) != nil
                      let temporary = current.providerRetirement.map {
                          CloudTreeUploadNames.isArtifact(name, tree: $0)
                      } == true
                      return bounded(path) && path.hasPrefix("/") && path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) &&
                          (path as NSString).deletingLastPathComponent == current.parentPath &&
                          (legacy || temporary)
                  }) else { throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"]) }
        }
        if current.folderRetirement != nil {
            guard (["remove", "localMove", "crossMove"].contains(kind) && previous == nil && nativeReplacement == nil) ||
                    (["replacement", "localMove", "crossMove"].contains(kind) && previous != nil && nativeReplacement != nil) else {
                throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"])
            }
        }
        if let proof = providerReplacement {
            guard proof.version == 1, ["replacement", "localMove", "crossMove"].contains(kind),
                  nativeReplacement == nil, let previous, let target = current.providerDirectoryIdentity,
                  previous.providerID == proof.previous.id, previous.providerID != current.providerID,
                  previous.name != current.name, previous.parentPath == current.parentPath,
                  previous.folderRetirement == nil, previous.providerDirectoryIdentity == nil,
                  proof.previous.version == 1, proof.previous.provider == target.provider,
                  proof.previous.namespace == target.namespace, proof.previous.parentID == target.parentID,
                  [proof.previous.id, proof.previous.rootVersion, proof.previous.namespace, proof.previous.parentID, proof.previous.entryID].allSatisfy({ !$0.isEmpty && bounded($0) }),
                  proof.previous.childVersionsSHA256.count == 32 else {
                throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"])
            }
        }
        if let proof = nativeReplacement {
            guard proof.version == 1, ["replacement", "localMove", "crossMove"].contains(kind),
                  let previous, current.folderRetirement != nil,
                  proof.id == previous.id, !proof.id.isEmpty, bounded(proof.id),
                  previous.id != current.id, previous.name != current.name, previous.folderRetirement == nil, previous.parent == current.parent,
                  proof.drive == current.folderRetirement?.drive, !proof.drive.isEmpty,
                  bounded(proof.drive), !proof.rootVersion.isEmpty, bounded(proof.rootVersion),
                  proof.childVersionsSHA256.count == 32 else {
                throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"])
            }
        }
        if let source = sourceRestore {
            guard !source.endpoint.isEmpty, !source.account.isEmpty, bounded(source.endpoint, limit: 512),
                  bounded(source.account, limit: 1024), name(source.name), bounded(source.parent), bounded(source.parentPath) else {
                throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"])
            }
            if let data = source.googleNativeUndo {
                guard kind == "crossMove", data.count <= 16 * 1024,
                      let native = try? JSONDecoder().decode(CloudUndoPayload.self, from: data),
                      native.kind == "googleNativeRename", native.endpoint == source.endpoint, native.account == source.account,
                      native.current == source.recovery, native.originalName == source.name,
                      native.originalParent == nil, source.parent == nil,
                      native.current.path.map({ ($0 as NSString).deletingLastPathComponent }) == source.parentPath else {
                    throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"])
                }
                try native.validate()
            }
        }
        if let local = localSourceRestore {
            if let access = local.access {
                try access.validate(for: URL(fileURLWithPath: local.original))
                try access.validate(for: URL(fileURLWithPath: local.recovery))
                guard access.device == local.parentDevice, access.inode == local.parentInode else {
                    throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"])
                }
            }
            guard [local.original, local.recovery].allSatisfy({ $0.hasPrefix("/") && $0 != "/" && bounded($0) && !$0.split(separator: "/").contains("..") }),
                  local.original != local.recovery else {
                throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"])
            }
        }
        if let data = localCopyUndo {
            let record = try JSONDecoder().decode(FileUndoRecord.self, from: data)
            guard data.count <= 16 * 1024 * 1024, record.destination.isFileURL, record.destination.path != "/",
                  record.quarantinedSource == nil,
                  record.replacedBackup.map({ $0.isFileURL && $0.path != "/" && record.hasVerifiedRecoveryProof }) != false else {
                throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"])
            }
        }
        if let proof = nativeAtomicMove {
            let directoryV1 = proof.version == 1 && proof.isDirectory == nil && current.content == ["": "directory"]
            let fileV2 = proof.version == 2 && proof.isDirectory == false && current.content == ["": "file"] && originalParentPath == nil &&
                objects.allSatisfy { $0.content == ["": "file"] || $0.content == ["": "directory"] }
            guard ["nativeReplaceMove", "nativeMove"].contains(kind), directoryV1 || fileV2, !proof.drive.isEmpty, bounded(proof.drive),
                  current.parent?.isEmpty == false, originalName != nil, originalParent?.isEmpty == false,
                  kind == "nativeMove" ? previous == nil : previous.map({ current.id != $0.id && $0.parent == current.parent &&
                      $0.name == ".OpenCommander-Replaced-" + proof.nonce.uuidString && current.name != $0.name }) == true,
                  originalName != current.name || originalParent != current.parent,
                  nativeReplacement == nil, providerReplacement == nil, sourceRestore == nil, localSourceRestore == nil,
                  localCopyUndo == nil, retainedUploadPaths == nil,
                  objects.allSatisfy({ $0.path == nil && $0.parentPath == nil && $0.providerID == nil && $0.folderRetirement == nil &&
                      $0.sourceIdentity == nil && $0.providerSourceIdentity == nil && $0.providerDirectoryIdentity == nil && $0.providerRetirement == nil }) else {
                throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"])
            }
        } else if kind == "nativeReplaceMove" || kind == "nativeMove" { throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"]) }
        guard ["relocate", "replacement", "remove", "crossMove", "localMove", "downloadMove", "nativeReplaceMove", "nativeMove"].contains(kind), !endpoint.isEmpty, !account.isEmpty,
            bounded(endpoint, limit: 512), bounded(account, limit: 1024), bounded(originalParent), bounded(originalParentPath),
            originalName.map(name) != false, objects.allSatisfy({ object in
                !object.id.isEmpty && bounded(object.id) && name(object.name) && bounded(object.path) && bounded(object.parent) && bounded(object.parentPath) &&
                !object.content.isEmpty && object.content.count <= 100_000 && object.content.allSatisfy({ path, digest in
                    bounded(path) && !path.hasPrefix("/") && !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == "." || $0 == ".." }) &&
                    (digest == "directory" || (digest.hasPrefix("sha256:") && digest.utf8.count == 51) ||
                        (digest == "file" && path.isEmpty && nativeAtomicMove?.version == 2 && nativeAtomicMove?.isDirectory == false && ["nativeMove", "nativeReplaceMove"].contains(kind)))
                })
            }), kind != "replacement" || previous != nil,
            kind != "crossMove" || (sourceRestore != nil && (sourceRestore?.googleNativeUndo != nil || contentSource?.content == current.content)),
            kind != "localMove" || localSourceRestore != nil,
            kind != "downloadMove" || (localCopyUndo != nil && originalName != nil),
            kind != "relocate" || originalName != nil, try JSONEncoder().encode(self).count <= 16 * 1024 * 1024 else {
            throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"])
        }
    }
}

/// Legacy audit entries remain readable; new optional fields support safe
/// remote Undo and localized failures without treating online paths as files.
struct EarlierTransferFailure: Codable, Equatable {
    enum Reason: String, Codable {
        case reconnect = "transfer_nas_reconnect"
        case integrity = "transfer_integrity_changed"
        case legacy = "history_error_legacy"
    }
    var failure: HistoryFailure?
    var reason: Reason?
    var message: String? { reason.map { L10n.get($0.rawValue) } ?? failure?.transferMessage }
}

struct CloudOperationRecord: Codable, Equatable {
    let action: String
    let source: String
    let destination: String
    var createdAt = Date()
    var actionKey: String? = nil
    var identifier: String? = nil
    var undo: CloudUndoPayload? = nil
    var archiveGroup: UUID? = nil
    var retainedUploadPaths: [String]? = nil
    mutating func markUndoCompleted() {
        retainedUploadPaths = undo?.retainedUploadPaths ?? retainedUploadPaths
        undo = nil; status = "undone"; failure = nil; failureKey = nil
    }
    var status: String? = nil
    var failure: HistoryFailure? = nil
    var failureKey: String? = nil
    var earlierTransferFailure: EarlierTransferFailure? = nil
    var failureMessage: String? { failureKey.map { L10n.get($0) } ?? failure?.message }
    var canUndo: Bool { undo != nil && status != "undone" }
    var displayAction: String {
        if let actionKey { return L10n.get(actionKey) }
        // Match only established labels, not arbitrary provider error sentences.
        let keys = ["undo", "rename", "rename_button", "move_to_trash", "delete", "zip", "extract_archive", "duplicate", "remote_recovery", "folder", "copy", "move"]
        if let key = keys.first(where: { key in L10n.strings.values.contains { $0[key] == action } }) { return L10n.get(key) }
        return action
    }
}

enum OperationType: Codable {
    case delete(files: [FileUndoRecord])
    case move(files: [FileUndoRecord])
    case copy(files: [FileUndoRecord])
    case zip(record: FileUndoRecord)
    case rename(record: FileUndoRecord)
    case cloud(record: CloudOperationRecord)
}

/// Presentation only: never truncate the persistent audit or change Undo IDs.
enum HistoryPaging {
    static func pageCount(count: Int, size: Int = 50) -> Int {
        guard count > 0 else { return 0 }
        return (count - 1) / max(1, min(100, size)) + 1
    }

    static func indices(count: Int, page: Int, size: Int = 50) -> [Int] {
        guard count > 0 else { return [] }
        let size = max(1, min(100, size))
        let pages = pageCount(count: count, size: size)
        let page = max(0, min(pages - 1, page))
        let upper = count - page * size
        return Array((max(0, upper - size)..<upper).reversed())
    }
}

/// Desktop selection rules mirror the Linux context menu and ZIP toolbar.
enum DesktopInteractionPolicy {
    // Tree rendering must remain independent of metadata availability. The
    // separately resolved navigation target can use these same path components.
    static func treeListingPath(_ url: URL) -> String {
        var parts: [Substring] = []
        for part in url.path.split(separator: "/") {
            if part == ".." { _ = parts.popLast() }
            else if part != "." { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }

    /// Tree identity only: Foundation deliberately shortens /private/tmp to
    /// /tmp even after resolvingSymlinksInPath, which breaks parent matching.
    /// Do not use this spelling for a displayed path or a transfer destination.
    static func treePath(_ url: URL) -> String {
        guard let pointer = realpath(url.path, nil) else { return url.standardizedFileURL.path }
        defer { free(pointer) }
        return String(cString: pointer)
    }
    static func selection(clicked: String, visible: [String], selected: Set<String>, anchor: String?,
                          extend: Bool, toggle: Bool) -> (keys: Set<String>, anchor: String?) {
        guard let end = visible.firstIndex(of: clicked) else { return (selected, anchor) }
        if extend {
            let start = anchor.flatMap { visible.firstIndex(of: $0) } ?? end
            let range = Set(visible[min(start, end)...max(start, end)])
            return (toggle ? selected.union(range) : range, visible[start])
        }
        if toggle {
            var keys = selected
            if keys.contains(clicked) { keys.remove(clicked) } else { keys.insert(clicked) }
            return (keys, clicked)
        }
        return ([clicked], clicked)
    }
    static func contextSelection(clicked: String, selected: Set<String>) -> Set<String> {
        selected.contains(clicked) ? selected : [clicked]
    }

    static func adjacentRow(visible: [String], selected: Set<String>, anchor: String?, forward: Bool) -> Int? {
        guard !visible.isEmpty else { return nil }
        let focused = anchor.flatMap { selected.contains($0) ? visible.firstIndex(of: $0) : nil }
        let edge = forward
            ? visible.lastIndex(where: { selected.contains($0) })
            : visible.firstIndex(where: { selected.contains($0) })
        guard let current = focused ?? edge else { return forward ? 0 : visible.count - 1 }
        return forward ? min(current + 1, visible.count - 1) : max(current - 1, 0)
    }

    static func showsExtraction(archiveContext: Bool, selectedArchives: [Bool]) -> Bool {
        archiveContext || (!selectedArchives.isEmpty && selectedArchives.allSatisfy { $0 })
    }
}

/// Reject unsafe/ambiguous ZIP names before creating any output. Limits match
/// the Linux desktop implementation and also apply to preview materialization.
struct SafeArchiveLimits {
    static let maximumEntries = 100_000
    static let maximumBytes: UInt64 = 4 * 1024 * 1024 * 1024
    static let maximumPreviewBytes: UInt64 = 128 * 1024 * 1024
    private var paths = Set<String>()
    private var bytes: UInt64 = 0

    /// Compare validated lexical components. standardizedFileURL may resolve
    /// /private/tmp and append directory slashes differently for an existing
    /// staging root and its not-yet-existing child on Mac Catalyst.
    static func outputURL(for path: String, in root: URL) throws -> URL {
        var validation = SafeArchiveLimits()
        try validation.include(path: path, size: 0, symbolicLink: false)
        guard root.isFileURL else { throw CocoaError(.fileReadCorruptFile) }
        let output = root.appendingPathComponent(path)
        let parent = root.pathComponents.filter { $0 != "/" }
        let child = output.pathComponents.filter { $0 != "/" }
        guard child.count > parent.count, Array(child.prefix(parent.count)) == parent else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSDebugDescriptionErrorKey: "archive output path confinement"])
        }
        return output
    }

    mutating func include(path: String, size: UInt64, symbolicLink: Bool) throws {
        let name = path.hasSuffix("/") ? String(path.dropLast()) : path
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        guard !symbolicLink, !name.isEmpty, !name.hasPrefix("/"),
              !name.contains("\\"), !name.contains("\0"),
              !parts.contains(".."), !parts.contains("."), !parts.contains(""),
              !(parts.first?.contains(":") ?? false),
              paths.count < Self.maximumEntries, size <= Self.maximumBytes - bytes,
              paths.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted else {
            throw NSError(domain: "OpenCommander.ZIP", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: L10n.get("extract_unsafe")])
        }
        bytes += size
    }
}

/// Metadata only: never extracts archive contents or confuses a selected member
/// with the size/date of the physical container. Implicit directories are valid.
struct CommanderArchiveProperties {
    struct Member {
        let path: String
        let directory: Bool
        let size: Int64
        let compressed: Int64?
        let modified: Date?
    }
    let size: Int64
    let compressed: Int64?
    let modified: Date?
    let entries: Int?
    let wallClockTimestamp: Bool

    init(member: String, directory: Bool, members: [Member], wallClockTimestamp: Bool = false) throws {
        self.wallClockTimestamp = wallClockTimestamp
        guard members.count <= 100_000 else { throw CocoaError(.fileReadTooLarge) }
        guard Set(members.map(\.path)).count == members.count else { throw CocoaError(.fileReadCorruptFile) }
        if directory {
            let prefix = member.isEmpty ? "" : member.hasSuffix("/") ? member : member + "/"
            let selected = members.filter { $0.path == prefix || $0.path.hasPrefix(prefix) }
            guard member.isEmpty || !selected.isEmpty else { throw CocoaError(.fileNoSuchFile) }
            var total: Int64 = 0
            for item in selected where !item.directory {
                let next = total.addingReportingOverflow(item.size)
                guard item.size >= 0, !next.overflow else { throw CocoaError(.fileReadCorruptFile) }
                total = next.partialValue
            }
            size = total; compressed = nil; modified = selected.first(where: { $0.path == prefix })?.modified
            entries = selected.count
        } else {
            guard !member.isEmpty else { throw CocoaError(.fileNoSuchFile) }
            let selected = members.filter { $0.path == member }
            guard selected.count == 1, let item = selected.first, !item.directory, item.size >= 0,
                  item.compressed == nil || item.compressed! >= 0 else { throw CocoaError(.fileReadCorruptFile) }
            size = item.size; compressed = item.compressed; modified = item.modified; entries = nil
        }
    }

    var extraDescription: String {
        if let entries {
            return L10n.get("properties_archive_contents") + ": " + CommanderFileProperties.byteDescription(size)
                + "\n" + L10n.get("properties_archive_entries") + ": \(entries)"
        }
        return L10n.get("properties_compressed") + ": "
            + (compressed.map(CommanderFileProperties.byteDescription) ?? L10n.get("properties_unknown"))
            + (wallClockTimestamp ? "\n\n" + L10n.get("properties_zip_timestamp_note") : "")
    }

    var modifiedDescription: String {
        guard let modified else { return L10n.get("properties_unknown") }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: L10n.currentLanguage)
        formatter.dateStyle = .medium; formatter.timeStyle = .medium
        // ZIPFoundation decodes DOS wall-clock fields through timegm(), not an
        // actual UTC instant. Applying the viewer timezone a second time is wrong.
        if wallClockTimestamp { formatter.timeZone = TimeZone(secondsFromGMT: 0) }
        return formatter.string(from: modified)
    }

    static func storedZIPColumnDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}

/// A fresh, non-recursive snapshot of the selected entry, not a symlink's target.
/// A failed metadata read remains unknown; it must never become zero or “No”.
struct CommanderFileProperties {
    /// Provider timestamps describe instants. Present them using the same
    /// selected language and local time zone as local-file properties.
    static func onlineModifiedDescription(_ timestamp: String?, language: String = L10n.currentLanguage,
                                          timeZone: TimeZone = .current) -> String {
        guard let timestamp else { return L10n.get("properties_unknown") }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var date = parser.date(from: timestamp)
        if date == nil {
            parser.formatOptions = [.withInternetDateTime]
            date = parser.date(from: timestamp)
        }
        guard let date else { return L10n.get("properties_unknown") }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: language)
        formatter.timeZone = timeZone
        formatter.dateStyle = .medium; formatter.timeStyle = .medium
        return formatter.string(from: date)
    }
    static func byteDescription(_ value: Int64) -> String {
        if value < 1024 { return "\(value) B" }
        return L10n.fileSize(value) + " (\(value) B)"
    }
    let url: URL
    let isDirectory: Bool
    let isSymbolicLink: Bool
    let localizedTypeDescription: String?
    let size: Int64?
    let created: Date?
    let modified: Date?
    let accessed: Date?
    let permissions: String?
    let owner: String?
    let group: String?
    let linkTarget: String?
    let readable: Bool?
    let writable: Bool?
    let filesystem: String?
    let readOnly: Bool?
    let capacity: Int64?
    let available: Int64?
    private let folderEntry: stat?

    var canCalculateFolderSize: Bool { folderEntry != nil }

    private static func matches(_ entry: stat, at url: URL) -> Bool {
        var current = stat()
        return url.withUnsafeFileSystemRepresentation { pointer in
            guard let pointer, lstat(pointer, &current) == 0 else { return false }
            return current.st_dev == entry.st_dev && current.st_ino == entry.st_ino &&
                current.st_mode & S_IFMT == entry.st_mode & S_IFMT &&
                current.st_birthtimespec.tv_sec == entry.st_birthtimespec.tv_sec &&
                current.st_birthtimespec.tv_nsec == entry.st_birthtimespec.tv_nsec
        }
    }

    func folderSizeDescription(cancellation: Progress? = nil, timeout: TimeInterval = 10,
                               uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) -> String? {
        guard let folderEntry, cancellation?.isCancelled != true else { return nil }
        let deadline = uptime() + timeout
        guard uptime() < deadline else { return L10n.get("file_info_timeout") }
        let originalIsPresent = Self.matches(folderEntry, at: url)
        guard cancellation?.isCancelled != true else { return nil }
        guard uptime() < deadline else { return L10n.get("file_info_timeout") }
        guard originalIsPresent else { return L10n.get("properties_folder_entry_changed") }

        // Reserve a small part of the deadline to verify the selected folder
        // after a budget-limited scan, so a valid partial result can be shown.
        let scanDeadline = deadline - min(1, timeout / 10)
        let report = BoundedFolderSize.report(at: URL.nativeFileURL(url.path, isDirectory: true),
            timeout: scanDeadline - uptime(), cancellation: cancellation, uptime: uptime)
        guard cancellation?.isCancelled != true else { return nil }
        // Do not publish a size if the pathname or mount changed during the scan.
        // A late filesystem response must not extend the interactive time limit.
        guard uptime() < deadline else { return L10n.get("file_info_timeout") }
        let scanMatchesSelection = Self.matches(folderEntry, at: url)
        guard cancellation?.isCancelled != true else { return nil }
        guard uptime() < deadline else { return L10n.get("file_info_timeout") }
        guard scanMatchesSelection else { return L10n.get("properties_folder_entry_changed") }
        if report.limit == "folder_size_time_limit", report.files == 0, report.subfolders == 0 {
            return L10n.get("file_info_timeout")
        }
        return report.summary
    }

    static func isReadOnlyNTFS(at url: URL) -> Bool {
        var volume = statfs()
        guard statfs(url.path, &volume) == 0 else { return false }
        let native = withUnsafeBytes(of: volume.f_fstypename) { $0.prefix { $0 != 0 }.elementsEqual("ntfs".utf8) }
        return (native || isFSKitNTFS(volume)) &&
            (volume.f_flags & UInt32(MNT_RDONLY) != 0 || fsKitNTFSIsReadOnly(volume))
    }

    static func isReadOnlyFileSystem(at url: URL) -> Bool {
        var volume = statfs()
        guard statfs(url.path, &volume) == 0 else { return false }
        return volume.f_flags & UInt32(MNT_RDONLY) != 0 || fsKitNTFSIsReadOnly(volume)
    }

    static func hasSyntheticReadOnlyPermissions(at url: URL) -> Bool {
        var volume = statfs()
        return statfs(url.path, &volume) == 0 && fsKitNTFSIsReadOnly(volume)
    }

    static func isFSKitNTFS(_ volume: statfs) -> Bool {
        let filesystem = withUnsafeBytes(of: volume.f_fstypename) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        return filesystem == "openntfs" || filesystem == "openntfs2"
    }

    static func isLocalExt4(at url: URL) -> Bool {
        var volume = statfs()
        return statfs(url.path, &volume) == 0 && isLocalExt4(volume)
    }

    static func isLocalExt4(_ volume: statfs) -> Bool {
        guard volume.f_flags & UInt32(MNT_LOCAL) != 0 else { return false }
        return withUnsafeBytes(of: volume.f_fstypename) {
            $0.prefix { $0 != 0 }.elementsEqual("ext4".utf8)
        }
    }

    private static func fsKitNTFSIsReadOnly(_ volume: statfs, expectedDevice: dev_t? = nil) -> Bool {
        guard isFSKitNTFS(volume) else { return false }
        // FSKit may report a writable mount flag while the NTFS driver
        // exposes its read-only state in the volume root's mode.
        var root = stat()
        return withUnsafeBytes(of: volume.f_mntonname) { bytes in
            guard let path = bytes.baseAddress?.assumingMemoryBound(to: CChar.self),
                  lstat(path, &root) == 0 else { return false }
            return (expectedDevice == nil || root.st_dev == expectedDevice) &&
                root.st_mode & S_IFMT == S_IFDIR && root.st_mode & 0o222 == 0
        }
    }

    init(at url: URL, includeLocalizedType: Bool = false, readVolume: (URL) -> URLResourceValues? = {
        try? $0.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeIsReadOnlyKey])
    }, checkAccess: (UnsafePointer<CChar>, Int32) -> Int32 = access) {
        self.url = url
        var info = stat()
        let exists = url.withUnsafeFileSystemRepresentation { pointer in
            pointer.map { lstat($0, &info) == 0 } ?? false
        }
        let symbolicLink = exists && (info.st_mode & S_IFMT) == S_IFLNK
        isSymbolicLink = symbolicLink
        isDirectory = exists && (info.st_mode & S_IFMT) == S_IFDIR
        size = exists && !isDirectory ? Int64(info.st_size) : nil
        func date(_ value: timespec) -> Date? {
            guard exists, value.tv_sec != 0 || value.tv_nsec != 0 else { return nil }
            return Date(timeIntervalSince1970: Double(value.tv_sec) + Double(value.tv_nsec) / 1_000_000_000)
        }
        created = date(info.st_birthtimespec)
        modified = date(info.st_mtimespec)
        accessed = date(info.st_atimespec)
        permissions = exists ? String(format: "%04o", info.st_mode & 0o7777) : nil
        let attributes = exists ? try? FileManager.default.attributesOfItem(atPath: url.path) : nil
        let reportedLinkTarget = symbolicLink ? try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) : nil
        func permitted(_ mode: Int32) -> Bool? {
            // access() follows links. Its error may also mean that a remote
            // lookup failed, in which case the permissions are unknown.
            guard exists, !symbolicLink else { return nil }
            return url.withUnsafeFileSystemRepresentation { pointer -> Bool? in
                guard let pointer else { return nil }
                if checkAccess(pointer, mode) == 0 { return true }
                switch errno {
                case EACCES, EPERM: return false
                case EROFS where mode == W_OK: return false
                default: return nil
                }
            }
        }
        let reportedReadable = permitted(R_OK)
        let reportedWritable = permitted(W_OK)
        let reportedType = includeLocalizedType && exists && !isDirectory && !symbolicLink
            ? (try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey]))?.localizedTypeDescription
            : nil
        let volumeURL = isSymbolicLink ? url.deletingLastPathComponent() : url
        let reportedVolume = exists ? readVolume(volumeURL) : nil
        var volumeInfo = statfs()
        let hasVolume = exists && volumeURL.withUnsafeFileSystemRepresentation { pointer in
            pointer.map { statfs($0, &volumeInfo) == 0 } ?? false
        }
        // A remount or rename can bind the path to a different entry after lstat.
        let sameEntry = exists && Self.matches(info, at: url)
        localizedTypeDescription = sameEntry ? reportedType : nil
        folderEntry = sameEntry && isDirectory ? info : nil
        let checkedAttributes = sameEntry ? attributes : nil
        owner = exists ? checkedAttributes?[.ownerAccountName] as? String ?? String(info.st_uid) : nil
        group = exists ? checkedAttributes?[.groupOwnerAccountName] as? String ?? String(info.st_gid) : nil
        linkTarget = sameEntry ? reportedLinkTarget : nil
        readable = sameEntry ? reportedReadable : nil
        let volume = sameEntry ? reportedVolume : nil
        let detectedFilesystem = sameEntry && hasVolume ? withUnsafeBytes(of: &volumeInfo.f_fstypename) { bytes in
            String(cString: bytes.baseAddress!.assumingMemoryBound(to: CChar.self))
        } : nil
        filesystem = detectedFilesystem
        let kernelReadOnly = sameEntry && hasVolume ? (
            volumeInfo.f_flags & UInt32(MNT_RDONLY) != 0 ||
                Self.fsKitNTFSIsReadOnly(volumeInfo, expectedDevice: info.st_dev)
        ) : nil
        let effectiveReadOnly = kernelReadOnly == true ? true : volume?.volumeIsReadOnly ?? kernelReadOnly
        readOnly = effectiveReadOnly
        if effectiveReadOnly == true && !symbolicLink { writable = false }
        else { writable = sameEntry ? reportedWritable : nil }
        func volumeBytes(_ blocks: UInt64) -> Int64? {
            guard sameEntry, hasVolume, volumeInfo.f_bsize > 0,
                  volumeInfo.f_blocks > 0, blocks <= volumeInfo.f_blocks else { return nil }
            let (bytes, overflow) = blocks.multipliedReportingOverflow(by: UInt64(volumeInfo.f_bsize))
            return overflow ? nil : Int64(exactly: bytes)
        }
        capacity = volume?.volumeTotalCapacity.flatMap { $0 > 0 ? Int64($0) : nil } ?? volumeBytes(volumeInfo.f_blocks)
        available = volume?.volumeAvailableCapacity.flatMap { $0 >= 0 ? Int64($0) : nil } ?? volumeBytes(volumeInfo.f_bavail)
    }

    static func supplementalDescription(_ reported: [String: String] = [:], symbolicLink: Bool = false) -> String {
        let fields = ["properties_uri", "properties_accessed", "properties_owner", "properties_group",
                      "properties_readable", "properties_writable", "properties_filesystem", "properties_readonly",
                      "properties_capacity", "properties_available"]
        let keys = symbolicLink ? fields + ["properties_link_target"] : fields
        let unknown = L10n.get("properties_unknown")
        return keys.map { L10n.get($0) + ": " + (reported[$0] ?? unknown) }.joined(separator: "\n")
            + "\n\n" + L10n.get("properties_provider_note")
    }

    var extraDescription: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: L10n.currentLanguage)
        formatter.dateStyle = .medium; formatter.timeStyle = .medium
        func boolean(_ value: Bool?) -> String? { value.map { L10n.get($0 ? "properties_yes" : "properties_no") } }
        let fields = [
            "properties_uri": url.absoluteString, "properties_accessed": accessed.map(formatter.string),
            "properties_owner": owner, "properties_group": group,
            "properties_readable": boolean(readable), "properties_writable": boolean(writable),
            "properties_filesystem": filesystem, "properties_readonly": boolean(readOnly),
            "properties_capacity": capacity.map(Self.byteDescription), "properties_available": available.map(Self.byteDescription),
            "properties_link_target": linkTarget
        ]
        return Self.supplementalDescription(fields.compactMapValues { $0 }, symbolicLink: isSymbolicLink)
    }
}

enum NativeDirectoryContents {
    static let ext4NameConflictCode = 6

    static func children(of folder: URL, preservingPathBytes: Bool = false, includingSMBHiddenFiles: Bool = false,
                         check: () throws -> Void = {}) throws -> [URL] {
#if os(macOS) || targetEnvironment(macCatalyst)
        var volume = statfs()
        if statfs(folder.path, &volume) == 0, usesRawNames(volume) || (includingSMBHiddenFiles && isSMB(volume)) {
            let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(fd) }
            let rawNames = try names(in: fd, excludingSMBCompanions: includingSMBHiddenFiles, check: check)
            if CommanderFileProperties.isLocalExt4(volume) {
                try validateExt4Path(folder)
                try validateExt4Names(rawNames, in: folder)
                return rawNames.map { folder.appendingNativePath($0) }
            }
            // Existing snapshot digests use Foundation's path spelling.
            if preservingPathBytes { return rawNames.map { folder.appendingNativePath($0) } }
            return rawNames.map { folder.appendingPathComponent($0) }
        }
#endif
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    }

#if os(macOS) || targetEnvironment(macCatalyst)
    static func validateExt4Path(_ url: URL, allowingVerifiedCollisions: Bool = false) throws {
        guard url.isFileURL else { return }
        var child = url
        var parent = child.deletingLastPathComponent()
        while child.path != parent.path, CommanderFileProperties.isLocalExt4(at: parent) {
            let expected = child.lastPathComponent
            let fd = open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            try validateExt4Entry(expected, in: parent, fd: fd, allowingVerifiedCollisions: allowingVerifiedCollisions)
            child = parent
            parent = parent.deletingLastPathComponent()
        }
    }

    private static func validateExt4Entry(_ expected: String, in parent: URL, fd: Int32,
                                           allowingVerifiedCollisions: Bool) throws {
        defer { close(fd) }
        let matches = try directoryEntries(in: fd, maximumCount: nil).filter { $0.name == expected }
        if matches.count > 1 {
            guard allowingVerifiedCollisions, matches.contains(where: { $0.name.utf8.elementsEqual(expected.utf8) }),
                  namesResolveToListedInodes(matches, in: fd) else {
                throw ext4NameConflict(parent.appendingNativePath(expected))
            }
        } else if let entry = matches.first, !entry.name.utf8.elementsEqual(expected.utf8) {
            throw ext4NameConflict(parent.appendingNativePath(expected))
        }
    }

    static func namesHaveDistinctVerifiedInodes(_ entries: [(name: String, inode: ino_t)],
                                                resolve: (String) -> ino_t?) -> Bool {
        var inodes: Set<ino_t> = []
        for entry in entries {
            guard entry.inode != 0, inodes.insert(entry.inode).inserted,
                  resolve(entry.name) == entry.inode else { return false }
        }
        return true
    }

    private static func namesResolveToListedInodes(_ entries: [(name: String, inode: ino_t)], in fd: Int32) -> Bool {
        var parent = stat()
        guard fstat(fd, &parent) == 0 else { return false }
        return namesHaveDistinctVerifiedInodes(entries) { name in
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_dev == parent.st_dev else { return nil }
            return info.st_ino
        }
    }

    private static func validateExt4Names(_ names: [String], in folder: URL) throws {
        var seen: Set<String> = []
        for name in names where !seen.insert(name).inserted {
            // Swift compares canonically equivalent strings as equal even
            // when ext4 stores their UTF-8 bytes as separate entries.
            throw ext4NameConflict(folder.appendingNativePath(name))
        }
    }

    private static func ext4NameConflict(_ url: URL) -> NSError {
        NSError(domain: "OpenCommander.FileSafety", code: ext4NameConflictCode,
                userInfo: [NSLocalizedDescriptionKey: L10n.get("ext4_ambiguous_name") + "\n" + url.path])
    }

    static func localBrowserChildren(of folder: URL) throws -> [URL]? {
        var volume = statfs()
        guard statfs(folder.path, &volume) == 0 else { return nil }
        let smb = isSMB(volume)
        let ext4 = CommanderFileProperties.isLocalExt4(volume)
        guard usesRawNames(volume) || smb else { return nil }
        if ext4 { try validateExt4Path(folder, allowingVerifiedCollisions: true) }
        // Browser navigation accepts a directory alias. Keep its spelling in
        // returned URLs, while binding the actual directory for enumeration.
        let directory = ext4 ? folder : folder.resolvingSymlinksInPath()
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | (ext4 ? 0 : O_NOFOLLOW))
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        if ext4 {
            let entries = try directoryEntries(in: fd, maximumCount: nil)
            // Only the browser can expose verified siblings here. Recursive
            // transfer journals still match relative names using Swift String.
            let equivalents = Dictionary(grouping: entries, by: \.name)
            for group in equivalents.values where group.count > 1 {
                guard namesResolveToListedInodes(group, in: fd) else {
                    throw ext4NameConflict(folder.appendingNativePath(group[0].name))
                }
            }
            return entries.map { folder.appendingNativePath($0.name) }
        }
        return try names(in: fd, maximumCount: nil, excludingSMBCompanions: smb)
            .map { folder.appendingPathComponent($0) }
    }

    static func usesRawNames(_ volume: statfs) -> Bool {
        return volume.f_flags & UInt32(MNT_LOCAL) != 0
    }

    static func isSMB(_ volume: statfs) -> Bool {
        withUnsafeBytes(of: volume.f_fstypename) {
            $0.prefix { $0 != 0 }.elementsEqual("smbfs".utf8)
        }
    }

    static func isSMB(at folder: URL) -> Bool {
        var volume = statfs()
        return statfs(folder.path, &volume) == 0 && isSMB(volume)
    }

    /// Bind the spelling Foundation can open when a typed or saved SMB path
    /// uses different Unicode bytes. Keep an existing exact path, including
    /// a symlink, and never use the fallback to create a new path.
    static func browserPath(_ url: URL) -> URL {
        guard url.isFileURL else { return url }
        let path = url.path
        let foundationPath = URL(fileURLWithPath: path, isDirectory: url.hasDirectoryPath)
        guard !foundationPath.path.utf8.elementsEqual(path.utf8) else { return url }
        var info = stat()
        guard lstat(path, &info) == -1, errno == ENOENT,
              isSMB(at: foundationPath.deletingLastPathComponent()),
              lstat(foundationPath.path, &info) == 0 else { return url }
        return foundationPath
    }

    static func usesAppleDouble(_ volume: statfs) -> Bool {
        let filesystem = withUnsafeBytes(of: volume.f_fstypename) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        return filesystem == "exfat" || filesystem == "msdos" || filesystem == "ntfs" || CommanderFileProperties.isFSKitNTFS(volume)
    }

    static func nextName(in directory: UnsafeMutablePointer<DIR>) throws -> String? {
        try nextDirectoryEntry(in: directory)?.name
    }

    private static func nextDirectoryEntry(in directory: UnsafeMutablePointer<DIR>) throws -> (name: String, inode: ino_t)? {
        while true {
            errno = 0
            guard let row = readdir(directory) else {
                if errno == EINTR { continue }
                if errno != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                return nil
            }
            let name = withUnsafeBytes(of: &row.pointee.d_name) {
                String(bytes: $0.prefix { $0 != 0 }, encoding: .utf8)
            }
            guard let name else { throw CocoaError(.fileReadInapplicableStringEncoding) }
            if name != "." && name != ".." { return (name, row.pointee.d_ino) }
        }
    }

    // Reopen "." on the bound handle to get an independent directory offset.
    static func names(in fd: Int32, maximumCount: Int? = 100_000, excludingSMBCompanions: Bool = false,
                      check: () throws -> Void = {}) throws -> [String] {
        try directoryEntries(in: fd, maximumCount: maximumCount,
                             excludingSMBCompanions: excludingSMBCompanions, check: check).map(\.name)
    }

    private static func directoryEntries(in fd: Int32, maximumCount: Int?, excludingSMBCompanions: Bool = false,
                                         check: () throws -> Void = {}) throws -> [(name: String, inode: ino_t)] {
        var volume = statfs()
        guard fstatfs(fd, &volume) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let usesCompanions = usesAppleDouble(volume) || (excludingSMBCompanions && isSMB(volume))
        let scan = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard scan >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard let entries = fdopendir(scan) else {
            let code = errno
            close(scan)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        defer { closedir(entries) }
        var result: [(name: String, inode: ino_t)] = []
        while true {
            try check()
            guard let row = try nextDirectoryEntry(in: entries) else { return result }
            let name = row.name
            if usesCompanions, name.hasPrefix("._") {
                var entry = stat()
                guard fstatat(scan, name, &entry, AT_SYMLINK_NOFOLLOW) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                if entry.st_mode & S_IFMT == S_IFREG, isAppleDoubleCompanion(name, in: scan, entry: entry) { continue }
            }
            if let maximumCount, result.count >= maximumCount { throw CocoaError(.fileReadTooLarge) }
            result.append(row)
        }
    }

    static func isAppleDoubleCompanion(_ name: String, in directory: Int32, entry: stat) -> Bool {
        let siblingName = String(name.dropFirst(2))
        guard !siblingName.isEmpty, siblingName != ".", siblingName != "..", entry.st_size >= 38 else { return false }
        var linked = stat(), opened = stat()
        guard fstatat(directory, siblingName, &linked, AT_SYMLINK_NOFOLLOW) == 0, linked.st_dev == entry.st_dev,
              [S_IFREG, S_IFDIR, S_IFLNK].contains(linked.st_mode & S_IFMT) else { return false }
        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard fstat(fd, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG,
              opened.st_dev == entry.st_dev, opened.st_ino == entry.st_ino, opened.st_size == entry.st_size else { return false }
        var header = [UInt8](repeating: 0, count: 26)
        guard pread(fd, &header, header.count, 0) == header.count,
              header.prefix(8).elementsEqual([0, 5, 22, 7, 0, 2, 0, 0]) else { return false }
        let count = Int(header[24]) * 256 + Int(header[25])
        guard (1...64).contains(count) else { return false }
        var descriptors = [UInt8](repeating: 0, count: count * 12)
        let payloadStart = Int64(header.count + descriptors.count)
        guard payloadStart <= entry.st_size,
              pread(fd, &descriptors, descriptors.count, off_t(header.count)) == descriptors.count else { return false }
        func bigEndianWord(at index: Int) -> Int64 {
            descriptors[index..<(index + 4)].reduce(0) { ($0 << 8) | Int64($1) }
        }
        var hasMacMetadata = false
        for index in stride(from: 0, to: descriptors.count, by: 12) {
            let id = bigEndianWord(at: index)
            let offset = bigEndianWord(at: index + 4)
            let length = bigEndianWord(at: index + 8)
            guard id > 1, offset >= payloadStart, offset + length <= entry.st_size else { return false }
            hasMacMetadata = hasMacMetadata || id == 2 || id == 9
        }
        return hasMacMetadata
    }
#endif
}

enum BoundedFolderSize {
    struct Report {
        var bytes: Int64 = 0
        var entries = 0
        var files = 0
        var subfolders = 0
        var errors = 0
        var limit: String?
        var complete: Bool { errors == 0 && limit == nil }
        var summary: String {
            // Match regular-file properties, including the language-neutral B
            // unit below 1 KiB instead of a system-language "bytes" label.
            let size = CommanderFileProperties.byteDescription(bytes)
            let counts = "\(L10n.get("files")): \(files) · \(L10n.get("folder_size_subfolders")): \(subfolders)"
            if complete { return size + "\n" + counts }
            let partial = String(format: L10n.get("folder_size_partial"), size, entries, errors,
                                 limit.map { L10n.get($0) } ?? L10n.get("folder_size_read_errors"))
            return partial + "\n" + counts
        }
    }

    /// Interactive properties may report a lower bound. Transfer verification
    /// continues to use the throwing, all-or-nothing `bytes` function below.
    static func report(at root: URL, timeout: TimeInterval = 10, maximumEntries: Int = 100_000,
                       cancellation: Progress? = nil,
                       uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) -> Report {
        var result = Report()
        let start = uptime()
        func withinBudget() -> Bool {
            let elapsed = uptime() - start
            if cancellation?.isCancelled == true {
                result.limit = "history_error_cancelled"; return false
            }
            if elapsed >= timeout {
                result.limit = "folder_size_time_limit"; return false
            }
            return true
        }
        guard withinBudget() else { return result }
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]
        let rootValues = try? root.resourceValues(forKeys: keys)
        guard withinBudget() else { return result }
        guard rootValues?.isDirectory == true, rootValues?.isSymbolicLink != true else {
            result.errors = 1; return result
        }
        func countFile(bytes: Int64?) -> Bool {
            result.files += 1
            guard let bytes, bytes >= 0 else { result.errors += 1; return true }
            let sum = result.bytes.addingReportingOverflow(bytes)
            guard !sum.overflow else { result.limit = "folder_size_overflow"; return false }
            result.bytes = sum.partialValue
            return true
        }
#if os(macOS) || targetEnvironment(macCatalyst)
        var volume = statfs()
        if statfs(root.path, &volume) == 0,
           NativeDirectoryContents.usesRawNames(volume) || NativeDirectoryContents.isSMB(volume) {
            // Foundation hides every ._ name, even an ordinary file.
            // Read the directory entries directly on local and SMB volumes.
            let usesCompanions = NativeDirectoryContents.usesAppleDouble(volume) || NativeDirectoryContents.isSMB(volume)
            var pending: [(path: String, identity: (device: dev_t, inode: ino_t)?)] = [(root.path, nil)]
            var rootDevice: dev_t?
            while let (path, identity) = pending.popLast(), withinBudget() {
                let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard fd >= 0 else { result.errors += 1; continue }
                guard let directory = fdopendir(fd) else { close(fd); result.errors += 1; continue }
                defer { closedir(directory) }
                var opened = stat()
                guard fstat(fd, &opened) == 0,
                      identity.map({ $0.device == opened.st_dev && $0.inode == opened.st_ino }) != false else {
                    result.errors += 1; continue
                }
                if rootDevice == nil { rootDevice = opened.st_dev }
                var first = true
                while first || withinBudget() {
                    first = false
                    let next: String?
                    do { next = try NativeDirectoryContents.nextName(in: directory) }
                    catch { result.errors += 1; break }
                    guard withinBudget() else { return result }
                    guard let name = next else { break }
                    guard result.entries < maximumEntries else { result.limit = "folder_size_entry_limit"; return result }
                    result.entries += 1
                    var info = stat()
                    guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                        result.errors += 1; continue
                    }
                    guard withinBudget() else { return result }
                    let kind = info.st_mode & S_IFMT
                    guard kind != S_IFLNK, !isRecoveryName(name, isDirectory: kind == S_IFDIR) else { continue }
                    if kind == S_IFDIR {
                        result.subfolders += 1
                        pending.append(((path as NSString).appendingPathComponent(name), (info.st_dev, info.st_ino)))
                    } else if kind == S_IFREG {
                        if usesCompanions, info.st_dev == rootDevice, name.hasPrefix("._") {
                            let companion = NativeDirectoryContents.isAppleDoubleCompanion(name, in: fd, entry: info)
                            guard withinBudget() else { return result }
                            if companion { continue }
                        }
                        if !countFile(bytes: info.st_size) { return result }
                    }
                }
            }
            return result
        }
#endif
        guard let items = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
            errorHandler: { _, _ in result.errors += 1; return withinBudget() }) else {
            result.errors += 1; return result
        }
        while withinBudget() {
            let next = items.nextObject()
            // On a network mount enumeration can return after the deadline,
            // including when the delayed result is end-of-directory.
            guard withinBudget(), let url = next as? URL else { break }
            guard result.entries < maximumEntries else { result.limit = "folder_size_entry_limit"; break }
            result.entries += 1
            do {
                let values = try url.resourceValues(forKeys: keys)
                guard withinBudget() else { break }
                if values.isSymbolicLink == true { continue }
                if isRecoveryName(url.lastPathComponent, isDirectory: values.isDirectory == true) {
                    if values.isDirectory == true { items.skipDescendants() }
                    continue
                }
                if values.isDirectory == true {
                    result.subfolders += 1
                } else if values.isRegularFile == true, !countFile(bytes: values.fileSize.map(Int64.init)) {
                    break
                }
            } catch {
                result.errors += 1
                guard withinBudget() else { break }
            }
        }
        return result
    }

    static func bytes(at root: URL, timeout: TimeInterval = 10, maximumEntries: Int = 100_000, excludingRecovery: Bool = false) throws -> Int64 {
        let deadline = Date().addingTimeInterval(timeout)
        var total: Int64 = 0
        var count = 0
        var enumerationError: Error?
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]
        guard let items = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
            errorHandler: { _, error in enumerationError = error; return false }) else {
            throw CocoaError(.fileReadNoPermission)
        }
        for case let url as URL in items {
            let values = try url.resourceValues(forKeys: keys)
            if excludingRecovery, values.isSymbolicLink != true,
               isRecoveryName(url.lastPathComponent, isDirectory: values.isDirectory == true) {
                if values.isDirectory == true { items.skipDescendants() }
                continue
            }
            count += 1
            guard count <= maximumEntries, Date() < deadline else { throw CocoaError(.userCancelled) }
            // DirectoryEnumerator does not descend through symlinks. Calling
            // skipDescendants on a leaf can instead skip the next real directory.
            if values.isSymbolicLink == true { continue }
            if values.isRegularFile == true {
                let sum = total.addingReportingOverflow(Int64(values.fileSize ?? 0))
                guard !sum.overflow else { throw CocoaError(.fileReadTooLarge) }
                total = sum.partialValue
            }
        }
        if let enumerationError { throw enumerationError }
        return total
    }
    static func isRecoveryName(_ name: String, isDirectory: Bool = true) -> Bool {
        // A completed move retains either the source file or source directory
        // under this exact UUID name for Undo. Other recovery namespaces are
        // directories; similarly named ordinary files must still contribute.
        let prefixes = isDirectory
            ? [".OpenCommanderExclusive-", ".OpenCommanderJob-", ".OpenCommanderTransfer-", ".OpenCommanderMoved-", ".OpenCommanderUndo-", ".OpenCommanderExtract-", ".OpenCommander-transfer-"]
            : [".OpenCommanderMoved-"]
        return prefixes.contains {
            name.hasPrefix($0) && UUID(uuidString: String(name.dropFirst($0.count))) != nil
        }
    }
}

/// Thread-safe cooperative cancellation. Partial copies exist only in staging.
final class FileOperationCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var requested = false
    func reset() { lock.lock(); requested = false; lock.unlock() }
    func cancel() { lock.lock(); requested = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return requested }
    func check() throws { if isCancelled { throw CocoaError(.userCancelled) } }

    static func copyAsync(_ source: URL, _ destination: URL) async throws {
        try Task.checkCancellation()
        let cancellation = FileOperationCancellation()
        let worker = Task.detached { try cancellation.copy(source, destination) }
        do {
            try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { cancellation.cancel() })
        } catch {
            try Task.checkCancellation()
            throw error
        }
        try Task.checkCancellation()
    }

    func copy(_ source: URL, _ destination: URL) throws {
        try Self.copy(source, destination, checkCancellation: check)
    }

    private final class CopyProgress {
        let check: () throws -> Void
        var cancellation: Error?

        init(_ check: @escaping () throws -> Void) { self.check = check }

        func update() -> Int32 {
            do {
                try check()
                return COPYFILE_CONTINUE
            } catch {
                cancellation = error
                return COPYFILE_QUIT
            }
        }
    }

    static func copy(_ source: URL, _ destination: URL, checkCancellation: () throws -> Void) throws {
        try checkCancellation()
        try withoutActuallyEscaping(checkCancellation) { check in
            guard let state = copyfile_state_alloc() else { throw POSIXError(.ENOMEM) }
            defer { copyfile_state_free(state) }
            let progress = CopyProgress(check)
            let callback: copyfile_callback_t = { _, _, _, _, _, context in
                guard let context else { return COPYFILE_QUIT }
                return Unmanaged<CopyProgress>.fromOpaque(context).takeUnretainedValue().update()
            }
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(progress).toOpaque())
            let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW_SRC | COPYFILE_EXCL)
            let result = copyfile(source.path, destination.path, state, flags)
            let code = errno
            if let cancellation = progress.cancellation { throw cancellation }
            try check()
            guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
        }
    }
}

/// Captures the link itself. Foundation path conversion may normalize the
/// stored target, which is an opaque byte string to the filesystem.
struct NativeSymbolicLink {
    let target: Data
    let device: dev_t
    let inode: ino_t

    init(at url: URL) throws {
        var before = stat()
        guard lstat(url.path, &before) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard before.st_mode & S_IFMT == S_IFLNK else { throw POSIXError(.EINVAL) }

        var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX) + 1)
        let capacity = buffer.count
        let count = buffer.withUnsafeMutableBytes { bytes in
            readlink(url.path, bytes.baseAddress!, capacity)
        }
        guard count >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard count > 0, count < capacity else { throw POSIXError(.ENAMETOOLONG) }

        var after = stat()
        guard lstat(url.path, &after) == 0, after.st_mode & S_IFMT == S_IFLNK,
              after.st_dev == before.st_dev, after.st_ino == before.st_ino, after.st_size == before.st_size,
              after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec,
              after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec else { throw POSIXError(.ESTALE) }
        target = Data(buffer.prefix(count))
        device = after.st_dev
        inode = after.st_ino
    }

    /// Create exclusively. A concurrent file or link at the destination is
    /// left untouched by the kernel, including a dangling symbolic link.
    func create(at url: URL) throws -> Self {
        var terminated = target
        terminated.append(0)
        let result = terminated.withUnsafeBytes { bytes in
            symlink(bytes.baseAddress!.assumingMemoryBound(to: CChar.self), url.path)
        }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let written = try Self(at: url)
        guard written.target == target else { throw POSIXError(.ESTALE) }
        return written
    }
}

/// File operations kept separate from UIKit so failure paths can be tested with fixtures.
enum SafeFileOperations {
    static func distinctNamesInSameDirectory(_ source: URL, _ destination: URL) -> Bool {
        source.isFileURL && destination.isFileURL &&
            source.deletingLastPathComponent().standardizedFileURL == destination.deletingLastPathComponent().standardizedFileURL &&
            !["", ".", ".."].contains(destination.lastPathComponent) &&
            source.lastPathComponent.caseInsensitiveCompare(destination.lastPathComponent) != .orderedSame
    }

    static func validNewFileName(_ name: String) -> Bool {
        !name.isEmpty && ![".", ".."].contains(name) &&
            !name.contains("/") && !name.contains(":") && !name.contains("\0")
    }
    /// Exclusive creation never truncates an existing entry (including a dangling
    /// link). Bind Undo to our still-open empty inode, not to a later occupant.
    static func createEmptyFile(_ destination: URL, beforeProof: (() throws -> Void)? = nil) throws -> FileUndoRecord {
        guard destination.isFileURL, validNewFileName(destination.lastPathComponent) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
#if os(macOS) || targetEnvironment(macCatalyst)
        try NativeDirectoryContents.validateExt4Path(destination)
#endif
        let fd = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        var original = stat()
        guard fstat(fd, &original) == 0, original.st_mode & S_IFMT == S_IFREG,
              original.st_size == 0, original.st_nlink == 1, fsync(fd) == 0 else { throw conflict(destination) }
        try beforeProof?()
        let provider = providerLocation(destination)
        let proof = try snapshot(destination, providerIdentity: provider)
        var current = stat(), named = stat()
        guard fstat(fd, &current) == 0, lstat(destination.path, &named) == 0,
              current.st_dev == original.st_dev, current.st_ino == original.st_ino,
              named.st_dev == current.st_dev, named.st_ino == current.st_ino,
              current.st_size == 0, named.st_size == 0, current.st_nlink == 1, named.st_nlink == 1,
              current.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec,
              current.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec,
              current.st_ctimespec.tv_sec == original.st_ctimespec.tv_sec,
              current.st_ctimespec.tv_nsec == original.st_ctimespec.tv_nsec else { throw conflict(destination) }
        let directory = open(destination.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(directory) }
        guard fsync(directory) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return FileUndoRecord(source: destination, destination: destination, replacedBackup: nil,
                              createdFile: true, expectedCreationSnapshot: proof)
    }
    static func clipboardSourcesAvailable(_ urls: [URL]) -> Bool {
        !urls.isEmpty && urls.allSatisfy { $0.isFileURL && exists($0) }
    }
    static func exists(_ url: URL) -> Bool {
        // Includes dangling symlinks: these are still occupied destination names.
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    static func isExclusiveRenameUnsupported(_ error: Error) -> Bool {
        let status = error as NSError
        return status.domain == NSPOSIXErrorDomain &&
            (status.code == Int(ENOTSUP) || status.code == Int(EOPNOTSUPP))
    }

    /// Same-directory rename, including case-only changes on case-insensitive
    /// volumes. Never use an overwriting POSIX rename or a two-hop temporary
    /// name: the latter leaves the original name lost across process failure.
    static func renameEntry(_ source: URL, to destination: URL, checkCancellation: () throws -> Void = {}) throws {
        guard source.isFileURL, destination.isFileURL,
              source.deletingLastPathComponent().standardizedFileURL == destination.deletingLastPathComponent().standardizedFileURL,
              !["", ".", ".."].contains(destination.lastPathComponent) else { throw CocoaError(.fileWriteInvalidFileName) }
#if os(macOS) || targetEnvironment(macCatalyst)
        try NativeDirectoryContents.validateExt4Path(source)
        try NativeDirectoryContents.validateExt4Path(destination)
#endif
        if source.path == destination.path { return }
        try checkCancellation()
        let parent = destination.deletingLastPathComponent()
        if CommanderFileProperties.isReadOnlyFileSystem(at: parent) { throw POSIXError(.EROFS) }
        let fm = FileManager.default
        // Two distinct hard links can share an inode. Their existing spelling
        // must still be a conflict, not mistaken for a case-only alias.
        let names = try fm.contentsOfDirectory(atPath: parent.path)
        if names.contains(destination.lastPathComponent) {
            throw CocoaError(.fileWriteFileExists)
        }
#if os(macOS) || targetEnvironment(macCatalyst)
        try prepareICloudRenameSource(source, check: checkCancellation)
#endif
        try checkCancellation()
#if os(macOS) || targetEnvironment(macCatalyst)
        // APFS permits an atomic case-only rename with RENAME_EXCL while
        // refusing a target introduced after the directory preflight.
        let sourceName = source.lastPathComponent, destinationName = destination.lastPathComponent
        let caseOnly = sourceName.caseInsensitiveCompare(destinationName) == .orderedSame
        if renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) != 0 {
            let exclusiveError = POSIXErrorCode(rawValue: errno) ?? .EIO
            guard isExclusiveRenameUnsupported(POSIXError(exclusiveError)), caseOnly, names.contains(sourceName) else {
                throw POSIXError(exclusiveError)
            }
            let directory = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard directory >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(directory) }
            var filesystem = statfs()
            var current = stat(), alias = stat()
            // On case-insensitive NTFS and SMB, both spellings must resolve
            // to the same entry. The fallback cannot publish a distinct name.
            guard fstatfs(directory, &filesystem) == 0,
                  CommanderFileProperties.isFSKitNTFS(filesystem) ||
                  (NativeDirectoryContents.isSMB(filesystem) &&
                   (try? parent.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
                       .volumeSupportsCaseSensitiveNames == false),
                  fstatat(directory, sourceName, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  fstatat(directory, destinationName, &alias, AT_SYMLINK_NOFOLLOW) == 0,
                  current.st_dev == alias.st_dev, current.st_ino == alias.st_ino,
                  current.st_nlink == 1 || current.st_mode & S_IFMT == S_IFDIR else {
                throw POSIXError(exclusiveError)
            }
            try checkCancellation()
            guard renameat(directory, sourceName, directory, destinationName) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            var renamed = stat()
            guard fstatat(directory, destinationName, &renamed, AT_SYMLINK_NOFOLLOW) == 0,
                  renamed.st_dev == current.st_dev, renamed.st_ino == current.st_ino else {
                throw conflict(destination)
            }
        }
        // A case-insensitive lookup can resolve both spellings even when a
        // filesystem acknowledged the rename without changing the directory.
        if caseOnly, try !fm.contentsOfDirectory(atPath: parent.path).contains(destinationName) {
            throw POSIXError(.EIO)
        }
#else
        try fm.moveItem(at: source, to: destination)
#endif
    }

    static func conflict(_ url: URL) -> NSError {
        NSError(domain: "OpenCommander.FileSafety", code: 1,
                userInfo: [NSLocalizedDescriptionKey: L10n.get("undo_changed") + "\n" + url.path])
    }

    /// Provider reconciliation may replace an inode without changing the file.
    /// Restrict the relaxed identity format to known per-user provider roots.
    private static let providerRoots = ["Library/CloudStorage", "Library/Mobile Documents"]

    static func providerLocation(_ url: URL, home: URL? = nil) -> Bool {
        isInProviderRoot(url, home: home, roots: providerRoots)
    }

    static func maySynchronizeExternally(_ destination: URL, home: URL? = nil, treatingAsDirectory: Bool = false) -> Bool {
        let parent = treatingAsDirectory ? destination : destination.deletingLastPathComponent()
        if isInProviderRoot(parent, home: home, roots: providerRoots,
                            includingRoot: true) { return true }
        var filesystem = statfs()
        guard statfs(parent.path, &filesystem) == 0 else { return false }
        if filesystem.f_flags & UInt32(MNT_LOCAL) == 0 { return true }
        let type = withUnsafeBytes(of: &filesystem.f_fstypename) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self).lowercased()
        }
        return type.hasPrefix("fuse") || type.hasPrefix("macfuse") || type.hasPrefix("osxfuse")
    }

    private static func isInProviderRoot(_ url: URL, home: URL?, roots: [String], includingRoot: Bool = false) -> Bool {
        let userHome = home ?? getpwuid(getuid()).map { URL(fileURLWithPath: String(cString: $0.pointee.pw_dir)) }
            ?? URL(fileURLWithPath: NSHomeDirectory())
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        return roots.contains { component in
            let root = userHome.appendingPathComponent(component).resolvingSymlinksInPath().standardizedFileURL.path
            return path.hasPrefix(root + "/") || (includingRoot && path == root)
        }
    }

    static func snapshot(_ url: URL, rootName: String? = nil, contentOnly: Bool = false, providerIdentity: Bool = false,
                         progress: ((Int64) -> Void)? = nil, verifiedFile: (() -> Void)? = nil,
                         verifiedEntry: ((String, Data) throws -> Void)? = nil,
                         inventory: (String, FileAttributeType, Data?) throws -> Void = { _, _, _ in },
                         regularModificationTime: ((String, Double?) throws -> Double?)? = nil,
                         ignoresICloudDirectoryTimes: Bool = false,
                         checkCancellation: () throws -> Void = {}) throws -> Data {
#if os(macOS) || targetEnvironment(macCatalyst)
        try NativeDirectoryContents.validateExt4Path(url)
#endif
        guard !ignoresICloudDirectoryTimes || isICloudDirectory(url) else { throw conflict(url) }
        return try snapshot(url, rootName: rootName, contentOnly: contentOnly, providerIdentity: providerIdentity,
                     matchingNearTimestamp: nil, progress: progress, verifiedFile: verifiedFile, verifiedEntry: verifiedEntry,
                     inventory: inventory,
                     regularModificationTime: regularModificationTime, ignoresICloudDirectoryTimes: ignoresICloudDirectoryTimes,
                     checkCancellation: checkCancellation)
    }

    static func isICloudDirectory(_ url: URL) -> Bool {
        var info = stat()
        return isICloudDriveLocation(url) && lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    static func iCloudDirectoryRenameSnapshot(_ url: URL, rootName: String? = nil,
                                              verifiedEntry: ((String, Data) throws -> Void)? = nil,
                                              checkCancellation: () throws -> Void = {}) throws -> Data {
        guard isICloudDirectory(url) else { throw conflict(url) }
        return try snapshot(url, rootName: rootName, contentOnly: false, providerIdentity: true,
                            matchingNearTimestamp: nil, progress: nil, verifiedFile: nil,
                            verifiedEntry: verifiedEntry, ignoresICloudDirectoryTimes: true,
                            checkCancellation: checkCancellation)
    }

    static func replacementUndoSnapshots(_ url: URL, destinationName: String, backupName: String,
                                         checkCancellation: () throws -> Void) throws -> (identity: Data, content: Data) {
        var content = Data()
        let identity = try snapshot(url, rootName: destinationName, contentOnly: false, providerIdentity: false,
                                    matchingNearTimestamp: nil, progress: nil, verifiedFile: nil,
                                    contentRootName: backupName, contentProof: { content = $0 },
                                    checkCancellation: checkCancellation)
        return (identity, content)
    }

    enum SMBDeletionComparison { case recoveryInode, relocation }

    static func smbDeletionSnapshots(_ url: URL, comparison: SMBDeletionComparison,
                                     checkCancellation: () throws -> Void = {}) throws -> (portable: Data, comparison: Data, relocation: Data?) {
        var alternate = Data()
        var relocation: Data?
        let portable = try snapshot(url, rootName: nil, contentOnly: false, providerIdentity: true,
                                    matchingNearTimestamp: nil, progress: nil, verifiedFile: nil,
                                    smbComparison: comparison, comparisonProof: { alternate = $0 },
                                    relocationProof: { relocation = $0 },
                                    checkCancellation: checkCancellation)
        return (portable, alternate, relocation)
    }

    static func matchesUndoSnapshot(_ expected: Data, at url: URL, providerIdentity: Bool, home: URL? = nil,
                                    verifiedEntry: ((String, Data) throws -> Void)? = nil,
                                    checkCancellation: () throws -> Void = {}) throws -> Bool {
        let iCloudFile = providerIdentity && expected.count == 32 && isICloudDriveLocation(url, home: home)
        return try snapshot(url, rootName: nil, contentOnly: false, providerIdentity: providerIdentity,
                            matchingNearTimestamp: iCloudFile ? expected : nil, progress: nil, verifiedFile: nil,
                            verifiedEntry: verifiedEntry,
                            checkCancellation: checkCancellation) == expected
    }

    static func isICloudDriveLocation(_ url: URL, home: URL? = nil) -> Bool {
        isInProviderRoot(url, home: home, roots: ["Library/Mobile Documents/com~apple~CloudDocs"])
    }

#if os(macOS) || targetEnvironment(macCatalyst)
    /// A metadata rename can succeed for a placeholder while the ensuing
    /// Undo snapshot fails. Materialize before mutation and keep the same entry.
    static func prepareICloudRenameSource(_ url: URL, check: () throws -> Void = {}) throws {
        guard isICloudDriveLocation(url) else { return }
        var selected = stat()
        guard lstat(url.path, &selected) == 0 else { throw conflict(url) }
        guard try prepareICloudSource(url, recursively: true, check: check) else { return }
        var ready = stat()
        guard lstat(url.path, &ready) == 0,
              selected.st_dev == ready.st_dev, selected.st_ino == ready.st_ino,
              selected.st_mode == ready.st_mode, selected.st_size == ready.st_size,
              selected.st_uid == ready.st_uid, selected.st_gid == ready.st_gid else { throw conflict(url) }
        // File Provider can update a directory's timestamp on child download.
        // The rename receipt verifies the tree independently of those updates.
        if ready.st_mode & S_IFMT == S_IFDIR { return }
        let elapsed = abs(selected.st_mtimespec.tv_nsec - ready.st_mtimespec.tv_nsec)
        guard selected.st_mtimespec.tv_sec == ready.st_mtimespec.tv_sec,
              elapsed == 0 || (ready.st_mode & S_IFMT == S_IFREG && elapsed <= 1_000) else {
            throw conflict(url)
        }
    }

    @discardableResult
    static func prepareICloudSource(_ url: URL, home: URL? = nil, recursively: Bool = false,
                                    check: () throws -> Void) throws -> Bool {
        guard isICloudDriveLocation(url, home: home) else { return false }
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
                                         .ubiquitousItemDownloadingErrorKey]
        var visited = 0
        var downloaded = false
        func materialize(_ url: URL) throws {
            try check()
            visited += 1
            guard visited <= 100_000 else { throw CocoaError(.fileReadTooLarge) }
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return }
            if recursively, info.st_mode & S_IFMT == S_IFDIR {
                for child in try manager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                    try materialize(child)
                }
                return
            }
            guard info.st_mode & S_IFMT == S_IFREG else { return }
            let item = url as NSURL
            guard let initial = try? url.resourceValues(forKeys: keys), initial.isUbiquitousItem == true,
                  initial.ubiquitousItemDownloadingStatus == .notDownloaded else { return }
            try check()
            // Pin the source only after File Provider has materialized its data.
            // Nonblocking proof reads can otherwise reject an evicted regular file.
            try manager.startDownloadingUbiquitousItem(at: url)
            let deadline = ProcessInfo.processInfo.systemUptime + 120
            while true {
                try check()
                item.removeAllCachedResourceValues()
                let values = try (item as URL).resourceValues(forKeys: keys)
                if let error = values.ubiquitousItemDownloadingError { throw error }
                if values.ubiquitousItemDownloadingStatus == .current ||
                    values.ubiquitousItemDownloadingStatus == .downloaded {
                    downloaded = true
                    return
                }
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw URLError(.timedOut) }
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
        try materialize(url)
        return downloaded
    }
#endif

    private static func snapshot(_ url: URL, rootName: String?, contentOnly: Bool, providerIdentity: Bool,
                                 matchingNearTimestamp: Data?, progress: ((Int64) -> Void)?, verifiedFile: (() -> Void)?,
                                 smbComparison: SMBDeletionComparison? = nil,
                                 comparisonProof: ((Data) -> Void)? = nil,
                                 relocationProof: ((Data) -> Void)? = nil,
                                 contentRootName: String? = nil, contentProof: ((Data) -> Void)? = nil,
                                 verifiedEntry: ((String, Data) throws -> Void)? = nil,
                                 inventory: (String, FileAttributeType, Data?) throws -> Void = { _, _, _ in },
                                 regularModificationTime: ((String, Double?) throws -> Double?)? = nil,
                                 ignoresICloudDirectoryTimes: Bool = false,
                                 checkCancellation: () throws -> Void) throws -> Data {
        let fm = FileManager.default
        var digest = SHA256()
        var comparisonDigest = smbComparison == nil ? nil : SHA256()
        var relocationDigest = smbComparison == .recoveryInode ? SHA256() : nil
        var contentDigest = contentProof == nil ? nil : SHA256()
        var nearbyDigests: [SHA256] = []
        var bytesRead: Int64 = 0
        progress?(0)
        func update(_ data: Data, alternate: Data? = nil, omitFromRelocation: Bool = false) {
            digest.update(data: data)
            comparisonDigest?.update(data: alternate ?? data)
            if !omitFromRelocation { relocationDigest?.update(data: data) }
            for index in nearbyDigests.indices { nearbyDigests[index].update(data: data) }
        }
        func encodedField(_ data: Data) -> Data {
            Data("\(data.count):".utf8) + data
        }
        func encodedField(_ string: String) -> Data {
            encodedField(Data(string.utf8))
        }
        func field(_ string: String) {
            update(encodedField(string))
        }
        func contentField(_ string: String, contentValue: String? = nil) {
            let value = encodedField(string)
            update(value)
            if contentDigest != nil { contentDigest?.update(data: contentValue.map(encodedField) ?? value) }
        }
        func visit(_ item: URL, relative: String) throws {
            try checkCancellation()
            var attributes = try fm.attributesOfItem(atPath: item.path)
            guard let type = attributes[.type] as? FileAttributeType else { throw conflict(item) }
            // Open before recording metadata. SMB can replace speculative cached
            // attributes on the first server open. Keep the same descriptor open
            // through verification instead of comparing pre-open and post-close
            // caches. O_NOFOLLOW also rejects a raced-in link.
            var input: FileHandle?
            var openedInfo = stat()
            if type == .typeRegular {
                let fd = open(item.path, O_RDONLY | O_NOFOLLOW)
                guard fd >= 0 else { throw conflict(item) }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                guard fstat(fd, &openedInfo) == 0, openedInfo.st_mode & S_IFMT == S_IFREG else {
                    try? handle.close(); throw conflict(item)
                }
                input = handle
                attributes = try fm.attributesOfItem(atPath: item.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular else { throw conflict(item) }
            }
            defer { try? input?.close() }
            contentField(item == url ? (rootName ?? item.lastPathComponent) : item.lastPathComponent,
                         contentValue: item == url ? contentRootName : nil)
            contentField(type.rawValue)
            if !contentOnly {
                if providerIdentity {
                    let device = encodedField(String(describing: attributes[.systemNumber]))
                    let inode = smbComparison == .recoveryInode ? encodedField(String(describing: attributes[.systemFileNumber])) : nil
                    update(device, alternate: inode)
                }
                if !providerIdentity || ignoresICloudDirectoryTimes { field(String(describing: attributes[.systemFileNumber])) }
                var timestamp = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970
                if ignoresICloudDirectoryTimes, type == .typeDirectory {
                    // Listing and downloading children can change the parent
                    // mtime. Keep inode, permissions, names and leaf content.
                    timestamp = nil
                }
                if type == .typeRegular, let regularModificationTime {
                    timestamp = try regularModificationTime(relative, timestamp)
                }
                if matchingNearTimestamp != nil, item == url, type == .typeRegular, let timestamp, timestamp.isFinite {
                    // iCloud can round the timestamp when rehydrating a file.
                    // Try only neighboring representable times within 1 µs,
                    // hashing the same remaining metadata and bytes once.
                    var earlier = timestamp, later = timestamp
                    for _ in 0..<4 {
                        earlier = earlier.nextDown
                        later = later.nextUp
                        for candidate in [earlier, later] where abs(candidate - timestamp) <= 0.000_001 {
                            var alternate = digest
                            alternate.update(data: encodedField(String(candidate)))
                            nearbyDigests.append(alternate)
                        }
                    }
                    digest.update(data: encodedField(String(timestamp)))
                } else {
                    // The SMB client can expose a different regular-file
                    // modification time once an exact entry is relocated.
                    // Every other field and all content still participate.
                    let omitTimestamp = type == .typeRegular && item != url
                    update(encodedField(String(timestamp ?? 0)),
                           alternate: smbComparison == .relocation && omitTimestamp ? Data() : nil,
                           omitFromRelocation: omitTimestamp)
                }
                for key in [FileAttributeKey.posixPermissions, .ownerAccountID, .groupOwnerAccountID] {
                    field(String(describing: attributes[key]))
                }
            }
            var entryDigest: Data?
            if type == .typeDirectory {
                let children = try NativeDirectoryContents.children(of: item, check: checkCancellation)
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                contentField(String(children.count))
                for child in children {
                    let childPath = relative.isEmpty ? child.lastPathComponent : relative + "/" + child.lastPathComponent
                    try autoreleasepool { try visit(child, relative: childPath) }
                }
                entryDigest = Data()
            } else if type == .typeSymbolicLink {
                let link = try NativeSymbolicLink(at: item)
                guard (attributes[.systemFileNumber] as? NSNumber)?.uint64Value == link.inode,
                      (attributes[.systemNumber] as? NSNumber)?.uint32Value == UInt32(bitPattern: link.device) else { throw conflict(item) }
                let value = encodedField(link.target)
                update(value)
                contentDigest?.update(data: value)
            } else if type == .typeRegular {
                var content = SHA256()
                guard let handle = input else { throw conflict(item) }
                while true {
                    let readBlock = try autoreleasepool { () throws -> Bool in
                        guard let data = try handle.read(upToCount: 64 * 1024), !data.isEmpty else { return false }
                        try checkCancellation()
                        content.update(data: data)
                        bytesRead += Int64(data.count); progress?(bytesRead)
                        return true
                    }
                    if !readBlock { break }
                }
                let digest = Data(content.finalize())
                update(digest)
                contentDigest?.update(data: digest)
                entryDigest = digest
            } else {
                throw conflict(item)
            }
            // Even provider proofs must reject replacement or mutation during
            // verification; inode relaxation applies only between snapshots.
            let after = try fm.attributesOfItem(atPath: item.path)
            if let input {
                var finished = stat()
                guard fstat(input.fileDescriptor, &finished) == 0,
                      openedInfo.st_dev == finished.st_dev, openedInfo.st_ino == finished.st_ino,
                      openedInfo.st_size == finished.st_size,
                      openedInfo.st_mtimespec.tv_sec == finished.st_mtimespec.tv_sec,
                      openedInfo.st_mtimespec.tv_nsec == finished.st_mtimespec.tv_nsec else { throw conflict(item) }
            }
            for key in [FileAttributeKey.systemNumber, .systemFileNumber, .type, .size,
                        .modificationDate, .posixPermissions, .ownerAccountID, .groupOwnerAccountID] {
                guard String(describing: attributes[key]) == String(describing: after[key]) else { throw conflict(item) }
            }
            try inventory(relative, type, entryDigest)
            if let verifiedEntry {
                guard let entryDigest else { throw conflict(item) }
                try verifiedEntry(relative, entryDigest)
            }
            if type != .typeDirectory { verifiedFile?() }
        }
        try visit(url, relative: "")
        try checkCancellation()
        if let comparisonDigest { comparisonProof?(Data(comparisonDigest.finalize())) }
        if let relocationDigest { relocationProof?(Data(relocationDigest.finalize())) }
        if let contentDigest { contentProof?(Data(contentDigest.finalize())) }
        let actual = Data(digest.finalize())
        if let expected = matchingNearTimestamp, actual != expected,
           nearbyDigests.contains(where: { Data($0.finalize()) == expected }) { return expected }
        return actual
    }

    /// File Providers may discard internal staging names during reconciliation.
    /// Keep an independently verified previous version outside the sync domain.
    static func privateRecoveryRoot() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true)
        let root = (CommanderProfile.alternate?.directory ?? support.appendingPathComponent("OpenCommander"))
            .appendingPathComponent("CloudRecovery", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        return root
    }

    /// Finish copying before displacing the old target. Staging is on the target volume.
    static func copyReplacing(source: URL, destination: URL, replace: Bool, recoveryRoot: URL? = nil,
                              copy: (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) },
                              publish: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }) throws -> URL? {
        let fm = FileManager.default
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".OpenCommanderTransfer-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        let payload = staging.appendingPathComponent("payload")
        let displacedTarget = staging.appendingPathComponent("previous")
        var backup = displacedTarget
        var displaced = false
        var keepRecovery = false
        defer {
            if !keepRecovery { try? fm.removeItem(at: staging) }
        }
        do {
            try copy(source, payload)
            if exists(destination) {
                guard replace else { throw conflict(destination) }
                let expectedContent = try snapshot(destination, rootName: "previous", contentOnly: true)
                if let recoveryRoot {
                    let original = try snapshot(destination)
                    let independent = recoveryRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    try fm.createDirectory(at: independent, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                    backup = independent.appendingPathComponent("previous")
                    try copy(destination, backup)
                    guard try snapshot(backup, contentOnly: true) == expectedContent,
                          try snapshot(destination) == original else { throw conflict(destination) }
                    // Never discard this verified recovery copy, including on failure.
                }
                try fm.moveItem(at: destination, to: displacedTarget)
                displaced = true
                guard exists(displacedTarget), exists(backup) else { throw conflict(destination) }
                guard try snapshot(displacedTarget, contentOnly: true) == expectedContent else { throw conflict(displacedTarget) }
            }
            try publish(payload, destination)
            keepRecovery = displaced
            return displaced ? backup : nil
        } catch {
            if displaced {
                // Never remove an unexpected destination just to restore the previous file.
                do {
                    guard !exists(destination) else { throw conflict(destination) }
                    if exists(displacedTarget) {
                        // Restore the actual displaced object, including any edit
                        // racing the final snapshot. Never discard that version.
                        try fm.moveItem(at: displacedTarget, to: destination)
                    } else if recoveryRoot != nil {
                        // Copy back; the independently verified backup remains recoverable.
                        try fm.copyItem(at: backup, to: destination)
                    } else { throw conflict(backup) }
                } catch let recoveryError {
                    keepRecovery = true
                    throw NSError(domain: "OpenCommander.FileSafety", code: 2,
                                  userInfo: [NSLocalizedDescriptionKey:
                                    L10n.get("recovery_retained", staging.path) + "\n" + backup.path + "\n" + recoveryError.localizedDescription,
                                             NSUnderlyingErrorKey: error])
                }
            }
            throw error
        }
    }
}

/// Archive parsing errors need an actionable explanation in the app language.
/// Do not imply that an unsupported encrypted archive has a password wizard.
enum CommanderArchiveFailure: Int, CustomNSError, LocalizedError {
    case empty = 2
    case unreadable = 3
    case destinationChanged = 4

    static var errorDomain: String { "OpenCommander.ZIP" }
    var errorCode: Int { rawValue }
    var errorDescription: String? { Self.messageKey(for: rawValue).map { L10n.get($0) } }

    static func messageKey(for code: Int) -> String? {
        switch code {
        case 1: return "extract_unsafe"
        case 2: return "archive_empty"
        case 3: return "archive_unreadable"
        case 4: return "transfer_destination_changed"
        default: return nil
        }
    }

    static func presentation(_ error: Error) -> String {
        let failure = HistoryFailure(error)
        if failure.domain == NSCocoaErrorDomain && [4, 260, 257, 513, 640, 3072].contains(failure.code) {
            return failure.message
        }
        if failure.domain == NSPOSIXErrorDomain { return failure.message }
        if failure.domain == errorDomain { return failure.message }
        if failure.domain == "OpenCommander.FileSafety" { return HistoryFailure.presentation(error) }
        return L10n.get("archive_unreadable")
    }
}

/// Filesystem errors that prevent confirming the outcome of an interrupted operation.
enum FilesystemConnectionFailure {
    static func matches(domain: String, code: Int) -> Bool {
        guard domain == NSPOSIXErrorDomain, let code = Int32(exactly: code) else { return false }
        return [ENOTCONN, ENETDOWN, ENETUNREACH, EHOSTDOWN, EHOSTUNREACH, ETIMEDOUT,
                ECONNRESET, ESTALE, EIO, ENXIO, ENODEV].contains(code)
    }
}

/// A destination readback conflict identifies a leaf relative to the admitted
/// target. It carries display information only, never permission to repair it.
struct TransferTargetReadbackFailure: Error {
    let relativePath: String
    let underlying: Error

    static func failedPath(_ relative: String?, in destination: String) -> String? {
        guard let relative, relative.utf8.count <= 4096, !relative.contains("\0"),
              relative.isEmpty || relative.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        return relative.isEmpty ? destination : destination + "/" + relative
    }
}

/// Store stable error identity, not an OS sentence in the system language.
/// Render using the current app language, including after restarting/switching language.
struct HistoryFailure: Codable, Equatable {
    static let recoveryNameUserInfoKey = "OpenCommanderRecoveryName"
    static let oneDriveDomain = "OpenCommander.OneDrive"
    private static let privateStoreDomain = "OpenCommander.CommanderPrivateStore.Failure"
    static var oneDriveSignInMessage: String {
        L10n.resolvedLanguage(L10n.currentLanguage) == "de"
            ? "Die OneDrive-Anmeldung fehlt oder ist abgelaufen. Melde dich erneut an."
            : "OneDrive sign-in is missing or has expired. Sign in again."
    }
    enum AccountAction: Equatable { case signIn, rebind }
    var accountAction: AccountAction? {
        if domain == Self.oneDriveDomain && code == 401 { return .signIn }
        guard domain == "OpenCommander.Cloud" else { return nil }
        switch providerKey {
        case "cloud_config_changed": return .rebind
        case "cloud_login_incomplete", "cloud_session_expired", "cloud_google_login_expired", "cloud_icloud_verification",
             "cloud_icloud_web_access", "cloud_icloud_login_denied", "cloud_icloud_drive_required",
             "cloud_setup_required": return .signIn
        default: return nil
        }
    }
    private static func recoveryName(_ value: String?, key: String?) -> String? {
        let prefix: String
        switch key {
        case "cloud_undo_changed": prefix = ".OpenCommander-Undo-"
        case "remote_replace_recovery": prefix = ".OpenCommander-Replaced-"
        default: return nil
        }
        guard let value, value.hasPrefix(prefix),
              let nonce = UUID(uuidString: String(value.dropFirst(prefix.count))),
              value == prefix + nonce.uuidString else { return nil }
        return value
    }
    private static func providerTemplate(_ domain: String, _ key: String?) -> String? {
        guard ["OpenCommander.Remote", "OpenCommander.Cloud"].contains(domain), let key,
              (["transfer_paths_busy", "transfer_nas_reconnect", "transfer_volume_reconnect"].contains(key) ||
                key.range(of: #"^(cloud|remote)_[a-z0-9_]+$"#, options: .regularExpression) != nil),
              let template = L10n.strings["en"]?[key] else { return nil }
        return template
    }
    private static func knownProviderKey(_ domain: String, _ key: String?) -> String? {
        guard let template = providerTemplate(domain, key) else { return nil }
        // History stores stable identity, not provider names or private paths.
        // Templates needing context cannot be rendered from that identity alone.
        let unescaped = template.replacingOccurrences(of: "%%", with: "")
        guard unescaped.range(of: #"%([0-9]+\$)?[-+ #0]*[0-9]*(\.[0-9]+)?(hh|h|ll|l|z|t|j|L)?[@diuoxXfFeEgGaAcspn]"#,
                              options: .regularExpression) == nil else { return nil }
        return key
    }
    private static func networkMessageKey(_ code: Int) -> String? {
        switch code {
        case NSURLErrorCancelled: return "history_error_cancelled"
        case NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost,
             NSURLErrorDNSLookupFailed, NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet:
            return "cloud_temporarily_unavailable"
        default: return nil
        }
    }
    /// Present coded OS errors in the app's selected language, rather than
    /// leaking the host OS language or private configuration paths into alerts.
    static func presentation(_ error: Error) -> String {
        let value = error as NSError
        if error is CancellationError || (value.domain == "Swift.CancellationError" && value.code == 1) {
            return L10n.get("history_error_cancelled")
        }
        if [NSCocoaErrorDomain, NSPOSIXErrorDomain, "OpenCommander.DurableFileCopy", "OpenCommander.NASExclusiveCopy", "OpenCommander.FileSafety"].contains(value.domain) { return HistoryFailure(error).message }
        if value.domain == NSOSStatusErrorDomain, value.code == -47 { return HistoryFailure(error).message }
        if value.domain == NSURLErrorDomain, networkMessageKey(value.code) != nil { return HistoryFailure(error).message }
        if ["OpenCommander.Remote", "OpenCommander.Cloud", CommanderArchiveFailure.errorDomain, privateStoreDomain].contains(value.domain) {
            return HistoryFailure(error).message
        }
        return error.localizedDescription
    }
    let domain: String
    let code: Int
    var providerKey: String? = nil
    // A generated recovery nonce only, never an arbitrary provider message,
    // private path, URL, filename or credential from an underlying error.
    var recoveryName: String? = nil
    init(_ error: Error) {
        let value = error as NSError
        domain = value.domain; code = value.code
        providerKey = Self.knownProviderKey(domain, value.localizedDescription)
        if domain == "OpenCommander.Cloud", (providerKey == "cloud_undo_changed" || providerKey == "remote_replace_recovery") {
            recoveryName = Self.recoveryName(value.userInfo[Self.recoveryNameUserInfoKey] as? String, key: providerKey)
        }
    }
    var message: String {
        let value = baseMessage
        if domain == "OpenCommander.Cloud", (providerKey == "cloud_undo_changed" || providerKey == "remote_replace_recovery"),
           let name = Self.recoveryName(recoveryName, key: providerKey) {
            return value + "\n" + L10n.get("recovery_retained", name)
        }
        return value
    }
    var transferMessage: String {
        if domain == "OpenCommander.Cloud", providerKey == "cloud_undo_account" {
            return L10n.get("cloud_transfer_original_connection")
        }
        return message
    }
    var undoMessage: String {
        // Preserve the stored transfer error identity while giving Undo its
        // own guidance for changed source or destination data.
        if domain == "OpenCommander.NASExclusiveCopy", [2, 3].contains(code) {
            return L10n.get("undo_changed")
        }
        return message
    }
    var isReadOnlyFileSystem: Bool {
        (domain == NSPOSIXErrorDomain && code == Int(EROFS)) ||
            (domain == NSCocoaErrorDomain && code == NSFileWriteVolumeReadOnlyError)
    }
    private var baseMessage: String {
        if let key = Self.knownProviderKey(domain, providerKey) { return L10n.get(key) }
        if domain == "OpenCommander.Volumes", code == Int(EBUSY) { return L10n.get("transfer_paths_busy") }
        if domain == "OpenCommander.Cloud", code == 403 { return L10n.get("history_error_permission") }
        if domain == Self.privateStoreDomain { return L10n.get("history_recovery_store_error") }
        if domain == CommanderArchiveFailure.errorDomain, let key = CommanderArchiveFailure.messageKey(for: code) {
            return L10n.get(key)
        }
        if isReadOnlyFileSystem { return L10n.get("history_error_readonly") }
        let key: String
        if domain == "Swift.CancellationError", code == 1 { key = "history_error_cancelled" }
        else if domain == Self.oneDriveDomain {
            switch code {
            case 401: return Self.oneDriveSignInMessage
            case 409: key = "history_error_exists"
            case 429: key = "cloud_rate_limited"
            case 500...599, NSURLErrorNotConnectedToInternet: key = "cloud_temporarily_unavailable"
            default: key = "history_error_generic"
            }
        }
        else if domain == "OpenCommander.DurableFileCopy" {
            // Raw values are an explicit stable wire contract in the engine.
            switch code {
            case 4: key = "history_error_cancelled"
            case 6: key = "transfer_target_volume_changed"
            case 7: key = "transfer_metadata_unsupported"
            case 9: key = "transfer_ntfs_legacy_restart"
            case 8: key = "transfer_source_volume_changed"
            case 0, 1, 2, 3, 5: key = "transfer_integrity_changed"
            default: key = "history_error_generic"
            }
        }
        else if domain == "OpenCommander.NASExclusiveCopy" {
            switch code {
            case 1: key = "history_error_exists"
            case 5: key = "transfer_metadata_unsupported"
            case 6: key = "transfer_exfat_name_too_long"
            case 7: key = "transfer_target_ownership_lost"
            case 8: key = "transfer_cancel_previous_metadata"
            case 9: key = "transfer_cancel_smb_claim"
            case 10: key = "transfer_smb_replace_refused"
            case 11: key = "transfer_nfs_ownership_claim_refused"
            case 0, 2, 3, 4: key = "transfer_integrity_changed"
            default: key = "history_error_generic"
            }
        }
        else if domain == "OpenCommander.FileSafety" {
            switch code {
            case 3: key = "undo_external_sync_unverified"
            case 4: key = "undo_source_volume_changed"
            case 5: key = "undo_destination_volume_changed"
            case NativeDirectoryContents.ext4NameConflictCode: key = "ext4_ambiguous_name"
            default: key = "undo_changed"
            }
        }
        else if domain == "OpenCommander.VolumeMount" {
            switch code {
            case 1: key = "volume_mount_locked"
            case 2: key = "volume_mount_failed"
            case 3: key = "volume_mount_path_missing"
            case 4: key = "volume_mount_linux_driver"
            default: key = "history_error_generic"
            }
        }
        else if domain == NSOSStatusErrorDomain, code == -47 {
            // fBsyErr: NSWorkspace reports an in-use volume with this code.
            key = "history_error_busy"
        }
        else if domain == NSCocoaErrorDomain {
            switch code {
            case 4, 260: key = "history_error_missing"
            case 257, 513: key = "history_error_permission"
            case 516: key = "history_error_exists"
            case 640: key = "history_error_space"
            case 3072: key = "history_error_cancelled"
            case NSUbiquitousFileUbiquityServerNotAvailable: key = "cloud_temporarily_unavailable"
            default: key = "history_error_generic"
            }
        } else if domain == NSPOSIXErrorDomain {
            switch Int32(code) {
            case ENOENT: key = "history_error_missing"
            case EACCES, EPERM: key = "history_error_permission"
            case EEXIST, ENOTEMPTY: key = "history_error_exists"
            case ENOSPC, EDQUOT: key = "history_error_space"
            case EBUSY: key = "history_error_busy"
            case ECANCELED: key = "history_error_cancelled"
            default: key = "history_error_generic"
            }
        } else if domain == NSURLErrorDomain {
            key = Self.networkMessageKey(code) ?? "history_error_generic"
        } else { key = "history_error_generic" }
        return L10n.get(key)
    }
}

struct TransferDirectoryCheck: Codable, Equatable {
    enum Side: String, Codable { case source, destination }
    let side: Side
    let relativePath: String
}

final class FileUndoRecord: Codable {
    let createdAt: Date
    let source: URL
    var displaySource: String? = nil
    /// Optional for backward-compatible decoding of histories written before folder Undo.
    private(set) var createdDirectory: Bool? = nil
    private(set) var createdFile: Bool? = nil
    let destination: URL
    let replacedBackup: URL?
    let quarantinedSource: URL?
    private var backupSnapshot: Data? = nil
    private var backupVerificationRequired: Bool? = nil
    private let quarantineSnapshot: Data?
    private let snapshot: Data?
    private var providerIdentity: Bool? = nil
    private var iCloudDirectoryRename: Bool? = nil
    struct ExclusivePublication: Codable {
        let stage: URL; let plan: Data; let previous: Data?
        var moving: Bool?
        var observedDates: Data?
        var payloadFlushUnconfirmed: Bool?
    }
    private let exclusivePublication: ExclusivePublication?
    private struct RestoredNTFSPublication: Codable {
        let original: URL
        let replacement: ExclusivePublication
    }
    private var restoredNTFSPublication: RestoredNTFSPublication?

    var hasUnpreservedDates: Bool { exclusivePublication?.observedDates != nil }
    var hasUnconfirmedPayloadFlush: Bool { exclusivePublication?.payloadFlushUnconfirmed == true }
    private var destinationReverted = false
    private var restorePublished: Bool? = nil
    private var nasRestoreStage: String? = nil
    private var nasMoveRestoreStage: String? = nil
    private struct UndoDirectory: Codable {
        let device: Int32
        let inode: UInt64
        let volume: UUID?
        let birthSeconds: Int?
        let birthNanoseconds: Int?

        init(at url: URL, privateOwned: Bool = true) throws {
            var info = stat()
            let status = privateOwned ? lstat(url.path, &info) : stat(url.path, &info)
            guard status == 0, info.st_mode & S_IFMT == S_IFDIR,
                  !privateOwned || (info.st_uid == getuid() && info.st_mode & 0o077 == 0) else {
                throw SafeFileOperations.conflict(url)
            }
            let fresh = URL.nativeFileURL(url.path, isDirectory: true)
            volume = (try? fresh.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString)
                .flatMap(UUID.init(uuidString:))
            var current = stat()
            let currentStatus = privateOwned ? lstat(url.path, &current) : stat(url.path, &current)
            guard currentStatus == 0, current.st_mode == info.st_mode, current.st_uid == info.st_uid,
                  current.st_dev == info.st_dev, current.st_ino == info.st_ino,
                  current.st_birthtimespec.tv_sec == info.st_birthtimespec.tv_sec,
                  current.st_birthtimespec.tv_nsec == info.st_birthtimespec.tv_nsec else {
                throw SafeFileOperations.conflict(url)
            }
            device = info.st_dev
            inode = info.st_ino
            birthSeconds = info.st_birthtimespec.tv_sec
            birthNanoseconds = info.st_birthtimespec.tv_nsec
        }

        func verify(at url: URL, privateOwned: Bool = true, source: Bool = false) throws {
            let current = try UndoDirectory(at: url, privateOwned: privateOwned)
            if let volume, volume != current.volume {
                let key = source ? "undo_source_volume_changed" : "undo_destination_volume_changed"
                throw NSError(domain: "OpenCommander.FileSafety", code: source ? 4 : 5,
                              userInfo: [NSLocalizedDescriptionKey: L10n.get(key)])
            }
            // Older intents have only a session device and an inode. Accept
            // their previous identity check without guessing a durable UUID.
            guard (volume != nil || device == current.device), inode == current.inode,
                  birthSeconds == nil || (birthSeconds == current.birthSeconds &&
                                         birthNanoseconds == current.birthNanoseconds) else {
                throw SafeFileOperations.conflict(url)
            }
        }

        func matchesOwnedDirectory(at url: URL) -> Bool {
            (try? verify(at: url)) != nil
        }
    }
    private struct LocalReplacementUndo: Codable {
        let id: UUID
        let stage: UndoDirectory
        let recovery: UndoDirectory?
        let restoredSnapshot: Data
        let sourceParent: UndoDirectory?
        let destinationParent: UndoDirectory?

        func verifyParents(source: URL, destination: URL) throws {
            try destinationParent?.verify(at: destination, privateOwned: false)
            try sourceParent?.verify(at: source, privateOwned: false, source: true)
        }
    }
    private var localReplacementUndo: LocalReplacementUndo? = nil
    private(set) var completed = false
    private(set) var deletionBatchID: UUID? = nil
    private(set) var deletionToSystemTrash: Bool? = nil
    func markTrashPurged() throws {
        guard deletionBatchID != nil, deletionToSystemTrash != nil, !completed,
              !SafeFileOperations.exists(destination) else { throw SafeFileOperations.conflict(destination) }
        completed = true
    }
    private(set) var renameBatchID: UUID? = nil
    private(set) var renameEntryID: UUID? = nil
    private struct ExclusiveRenameStage: Codable, Equatable {
        let url: URL
        let plan: Data
    }
    // Keep the journal key readable by existing NTFS history.
    private var ntfsRenameStage: ExclusiveRenameStage? = nil
    var hasExclusiveRenameStage: Bool { ntfsRenameStage != nil }
    var lastError: String?
    var lastFailure: HistoryFailure?
    var earlierTransferFailure: EarlierTransferFailure?
    var historyErrorMessage: String? {
        if let lastFailure { return lastFailure.undoMessage }
        // Legacy histories contain only a language-frozen OS sentence. Without
        // an error code do not guess the cause or expose English as German UI.
        return lastError == nil ? nil : L10n.get("history_error_legacy")
    }
    func setHistoryError(_ error: Error) {
        lastFailure = HistoryFailure(error)
        lastError = nil
    }

    init(source: URL, destination: URL, replacedBackup: URL?, quarantinedSource: URL? = nil, createdDirectory: Bool = false,
         createdFile: Bool = false, expectedCreationSnapshot: Data? = nil, expectedPublicationSnapshot: Data? = nil,
         expectedRenameSnapshot: Data? = nil, renameBatchID: UUID? = nil, renameEntryID: UUID? = nil,
         iCloudDirectoryRename: Bool = false,
         exclusivePublication: ExclusivePublication? = nil, deletionBatchID: UUID? = nil,
         deletionToSystemTrash: Bool? = nil, checkSnapshotCancellation: () throws -> Void = {}) {
        createdAt = Date()
        self.source = source
        self.destination = destination
        self.replacedBackup = replacedBackup
        self.quarantinedSource = quarantinedSource
        self.createdDirectory = createdDirectory ? true : nil
        self.createdFile = createdFile ? true : nil
        self.deletionBatchID = deletionBatchID; self.deletionToSystemTrash = deletionToSystemTrash
        self.renameBatchID = renameBatchID; self.renameEntryID = renameEntryID
        self.exclusivePublication = exclusivePublication
        backupVerificationRequired = replacedBackup != nil
        backupSnapshot = replacedBackup.flatMap {
            try? SafeFileOperations.snapshot($0, contentOnly: true, checkCancellation: checkSnapshotCancellation)
        }
        quarantineSnapshot = quarantinedSource.flatMap {
            try? SafeFileOperations.snapshot($0, checkCancellation: checkSnapshotCancellation)
        }
        // A read failure disables undo; it must never roll back an already completed move.
        providerIdentity = SafeFileOperations.providerLocation(destination)
        self.iCloudDirectoryRename = iCloudDirectoryRename ? true : nil
        let expectedSnapshot = expectedPublicationSnapshot ?? expectedCreationSnapshot ?? expectedRenameSnapshot
        // Exclusive publication verifies the destination against the journal.
        // A separate generic snapshot would re-read the entire destination.
        if let expectedSnapshot { snapshot = expectedSnapshot }
        else if exclusivePublication != nil { snapshot = nil }
        else if iCloudDirectoryRename { snapshot = try? SafeFileOperations.iCloudDirectoryRenameSnapshot(destination) }
        else { snapshot = try? SafeFileOperations.snapshot(destination, providerIdentity: providerIdentity == true) }
    }

    func verifyUnchangedDestination(checkCancellation: () throws -> Void = {},
                                    verifiedEntry: ((String, Data) throws -> Void)? = nil,
                                    publicationProgress: (Int64, Int64, TransferDirectoryCheck?) -> Void = { _, _, _ in },
                                    retrySMBReadback: Bool = false,
                                    publicationReadbackFailure: (String) -> Void = { _ in }) throws {
        guard !completed, !destinationReverted else { throw SafeFileOperations.conflict(destination) }
#if OPENCOMMANDER_NAS || targetEnvironment(macCatalyst)
        if hasExclusiveRenameStage {
            let (stage, _) = try verifiedExclusiveRenameStage()
            _ = try NASExclusiveCopy.verifiedUndo(stage, checkCancellation: checkCancellation)
            return
        }
#endif
        if let proof = exclusivePublication {
            guard verifiedEntry == nil else { throw SafeFileOperations.conflict(destination) }
            try checkCancellation()
#if OPENCOMMANDER_NAS || targetEnvironment(macCatalyst)
            if let restoredNTFSPublication {
                try NASExclusiveCopy.verifyPublicationOwnership(proof.stage, target: destination, plan: proof.plan,
                    previousFingerprint: proof.previous, moving: proof.moving == true, observedDates: proof.observedDates,
                    checkCancellation: checkCancellation, retainedNTFSTarget: restoredNTFSPublication.original)
                let restored = restoredNTFSPublication.replacement
                try NASExclusiveCopy.verifyPublicationOwnership(restored.stage, target: destination, plan: restored.plan,
                    previousFingerprint: nil, moving: false, observedDates: restored.observedDates,
                    checkCancellation: checkCancellation, progress: publicationProgress,
                    targetReadbackFailure: publicationReadbackFailure, bindNTFSInodes: true)
            } else {
                try NASExclusiveCopy.verifyPublicationOwnership(proof.stage, target: destination, plan: proof.plan,
                    previousFingerprint: proof.previous, moving: proof.moving == true,
                    observedDates: proof.observedDates, checkCancellation: checkCancellation, progress: publicationProgress,
                    retrySMBReadback: retrySMBReadback, targetReadbackFailure: publicationReadbackFailure)
            }
            return
#else
            throw SafeFileOperations.conflict(destination)
#endif
        }
        if providerIdentity == true, !SafeFileOperations.providerLocation(destination) { throw SafeFileOperations.conflict(destination) }
        guard let snapshot else { throw SafeFileOperations.conflict(destination) }
#if os(macOS) || targetEnvironment(macCatalyst)
        if providerIdentity == true {
            try SafeFileOperations.prepareICloudSource(destination, recursively: true, check: checkCancellation)
        }
#endif
        if iCloudDirectoryRename == true {
            guard try SafeFileOperations.iCloudDirectoryRenameSnapshot(destination, verifiedEntry: verifiedEntry,
                checkCancellation: checkCancellation) == snapshot else { throw SafeFileOperations.conflict(destination) }
            return
        }
        guard try SafeFileOperations.matchesUndoSnapshot(snapshot, at: destination,
            providerIdentity: providerIdentity == true, verifiedEntry: verifiedEntry, checkCancellation: checkCancellation) else {
            throw SafeFileOperations.conflict(destination)
        }

    }

    var hasVerifiedRecoveryProof: Bool { backupVerificationRequired == true && backupSnapshot != nil }
    var hasLocalReplacementUndoCheckpoint: Bool { localReplacementUndo != nil }
    func matchesRenameProof(_ proof: Data) -> Bool {
        snapshot == proof && replacedBackup == nil && quarantinedSource == nil && createdDirectory != true && createdFile != true &&
            !completed && !destinationReverted && restorePublished != true
    }
    func sameRenameIntent(as other: FileUndoRecord) -> Bool {
        renameBatchID == other.renameBatchID && renameEntryID == other.renameEntryID &&
            source == other.source && destination == other.destination && snapshot == other.snapshot &&
            iCloudDirectoryRename == other.iCloudDirectoryRename && ntfsRenameStage == other.ntfsRenameStage
    }

#if OPENCOMMANDER_NAS || targetEnvironment(macCatalyst)
    func bindExclusiveRenameStage(_ stage: URL) throws {
        guard renameBatchID != nil, renameEntryID != nil, ntfsRenameStage == nil else {
            throw SafeFileOperations.conflict(source)
        }
        ntfsRenameStage = .init(url: stage, plan: try NASExclusiveCopy.planFingerprint(stage))
        do { _ = try verifiedExclusiveRenameStage() }
        catch { ntfsRenameStage = nil; throw error }
    }

    private func verifiedExclusiveRenameStage() throws -> (URL, NASExclusiveCopy.Journal) {
        let prefix = ".OpenCommanderExclusive-"
        guard renameBatchID != nil, renameEntryID != nil, let saved = ntfsRenameStage, saved.url.isFileURL,
              saved.plan.count == 32,
              saved.url.deletingLastPathComponent().standardizedFileURL.path == source.deletingLastPathComponent().standardizedFileURL.path,
              saved.url.lastPathComponent.hasPrefix(prefix),
              UUID(uuidString: String(saved.url.lastPathComponent.dropFirst(prefix.count))) != nil else {
            throw SafeFileOperations.conflict(source)
        }
        let journal = try NASExclusiveCopy.inspect(saved.url)
        guard journal.source == source.path, journal.target == destination.path,
              journal.supportsSameDirectoryRename,
              try NASExclusiveCopy.planFingerprint(saved.url) == saved.plan else {
            throw SafeFileOperations.conflict(destination)
        }
        return (saved.url, journal)
    }

    private func undoExclusiveRename(checkCancellation: () throws -> Void) throws {
        let (stage, journal) = try verifiedExclusiveRenameStage()
        if journal.state == .completed || journal.state == .moving {
            guard let renameEntryID else { throw SafeFileOperations.conflict(source) }
            if try NASExclusiveCopy.reverseRename(stage, entryID: renameEntryID, check: checkCancellation) { return }
        }
        try checkCancellation()
        // With the selected original still at its old name, remove only
        // output the exclusive-transfer journal can prove it created.
        guard try matchesOriginalRenameSource() else { throw SafeFileOperations.conflict(source) }
        let cancelled = try NASExclusiveCopy.resume(stage, control: { .cancel }, discardCancelledPayload: true)
        guard cancelled == .cancelled, try matchesOriginalRenameSource() else { throw SafeFileOperations.conflict(source) }
    }

    func verifiedCompletedExclusiveRenameUndo() throws -> Bool {
        guard hasExclusiveRenameStage, let renameEntryID else { return false }
        let (stage, journal) = try verifiedExclusiveRenameStage()
        guard journal.state == .completed || journal.state == .moving else { return false }
        return try NASExclusiveCopy.renameUndoCompleted(stage, entryID: renameEntryID, check: {})
    }
#endif

    func matchesOriginalRenameSource() throws -> Bool {
#if os(macOS) || targetEnvironment(macCatalyst)
        if iCloudDirectoryRename == true {
            try SafeFileOperations.prepareICloudSource(source, recursively: true, check: {})
            return try SafeFileOperations.iCloudDirectoryRenameSnapshot(source, rootName: destination.lastPathComponent) == snapshot
        }
#endif
        return try SafeFileOperations.snapshot(source, rootName: destination.lastPathComponent,
            providerIdentity: SafeFileOperations.providerLocation(destination)) == snapshot
    }

    func verifyRecovery(checkCancellation: () throws -> Void = {}) throws {
        _ = try verifiedRecoverySnapshot(checkCancellation: checkCancellation)
    }

    private func verifiedRecoverySnapshot(verifiedEntry: ((String, Data) throws -> Void)? = nil,
                                          checkCancellation: () throws -> Void) throws -> Data? {
        // Check recovery before displacing the current version. A missing cloud
        // backup must leave the visible destination completely untouched.
        guard let backup = replacedBackup else { return nil }
        if backupVerificationRequired == true, backupSnapshot == nil { throw SafeFileOperations.conflict(backup) }
        let current = try SafeFileOperations.snapshot(backup, contentOnly: true, verifiedEntry: verifiedEntry,
                                                      checkCancellation: checkCancellation)
        if let backupSnapshot, current != backupSnapshot { throw SafeFileOperations.conflict(backup) }
        if let publication = exclusivePublication, let expected = publication.previous {
            try checkCancellation()
#if OPENCOMMANDER_NAS || targetEnvironment(macCatalyst)
            try NASExclusiveCopy.verifyReplacementBackup(backup, stage: publication.stage, plan: publication.plan,
                expected: expected, checkCancellation: checkCancellation)
#else
            throw SafeFileOperations.conflict(backup)
#endif
        }
        return current
    }

    private func copyVerifiedBackup(_ backup: URL, proof: Data, to payload: URL,
                                    checkCancellation: () throws -> Void) throws {
        try FileOperationCancellation.copy(backup, payload, checkCancellation: checkCancellation)
        guard try SafeFileOperations.snapshot(payload, rootName: backup.lastPathComponent, contentOnly: true,
                                               checkCancellation: checkCancellation) == proof else {
            throw SafeFileOperations.conflict(backup)
        }
    }

    private func isLocalAPFS(_ item: URL) -> Bool {
        let parent = item.deletingLastPathComponent()
        var filesystem = statfs()
        guard statfs(parent.path, &filesystem) == 0 else { return false }
        return withUnsafeBytes(of: filesystem.f_fstypename) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) == "apfs"
        } && !SafeFileOperations.maySynchronizeExternally(item)
    }

    private func canResumeLocalReplacement(move: Bool) -> Bool {
        guard isLocalAPFS(destination) else { return false }
        guard move else { return true }
        guard isLocalAPFS(source) else { return false }
        let sourceParent = source.deletingLastPathComponent()
        if let quarantinedSource {
            return quarantineSnapshot != nil &&
                quarantinedSource.deletingLastPathComponent().standardizedFileURL == sourceParent.standardizedFileURL
        }
        guard let origin = try? UndoDirectory(at: sourceParent, privateOwned: false),
              let target = try? UndoDirectory(at: destination.deletingLastPathComponent(), privateOwned: false) else { return false }
        return origin.device == target.device
    }

    private func undoLocalReplacement(move: Bool, backup: URL, proof: Data, at parent: URL, previousSnapshot: Data,
                                      checkCancellation: () throws -> Void, persist: () throws -> Void) throws {
        let fm = FileManager.default
        let id = localReplacementUndo?.id ?? UUID()
        let directMove = move && quarantinedSource == nil
        let sourceParent = source.deletingLastPathComponent()
        let stage = parent.appendingPathComponent(".OpenCommanderTransfer-" + id.uuidString, isDirectory: true)
        let recovery = directMove ? nil :
            parent.appendingPathComponent(".OpenCommanderUndo-" + id.uuidString, isDirectory: true)
        let payload = stage.appendingPathComponent("previous")
        let retained = recovery?.appendingPathComponent(destination.lastPathComponent) ?? source
        func renameExclusively(_ from: URL, to: URL) throws {
            guard renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        func verifyQuarantine(_ original: URL, at item: URL) throws {
            guard let quarantineSnapshot,
                  try SafeFileOperations.snapshot(item, rootName: original.lastPathComponent,
                                                  checkCancellation: checkCancellation) == quarantineSnapshot else {
                throw SafeFileOperations.conflict(item)
            }
        }
        func verifyPreparedRestore(_ item: URL, matching identity: Data?) throws -> Data {
            let proofs = try SafeFileOperations.replacementUndoSnapshots(item, destinationName: destination.lastPathComponent,
                                                                        backupName: backup.lastPathComponent,
                                                                        checkCancellation: checkCancellation)
            guard proofs.content == proof, identity == nil || proofs.identity == identity else {
                throw SafeFileOperations.conflict(item)
            }
            return proofs.identity
        }
        let startsNewRestore = localReplacementUndo == nil
        if startsNewRestore {
            if move && SafeFileOperations.exists(source) { throw SafeFileOperations.conflict(source) }
            let sourceIdentity = move ? try UndoDirectory(at: sourceParent, privateOwned: false) : nil
            let destinationIdentity = try UndoDirectory(at: parent, privateOwned: false)
            if move, let quarantinedSource { try verifyQuarantine(quarantinedSource, at: quarantinedSource) }
            try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let stageIdentity = try UndoDirectory(at: stage)
            do {
                try FileOperationCancellation.copy(backup, payload, checkCancellation: checkCancellation)
                let restoredSnapshot = try verifyPreparedRestore(payload, matching: nil)
                let recoveryIdentity = try recovery.map { directory in
                    try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                    return try UndoDirectory(at: directory)
                }
                localReplacementUndo = .init(id: id, stage: stageIdentity, recovery: recoveryIdentity,
                                             restoredSnapshot: restoredSnapshot, sourceParent: sourceIdentity,
                                             destinationParent: destinationIdentity)
            } catch {
                if stageIdentity.matchesOwnedDirectory(at: stage) { try? fm.removeItem(at: stage) }
                throw error
            }
        }
        guard let intent = localReplacementUndo, (intent.sourceParent != nil) == move else {
            throw SafeFileOperations.conflict(destination)
        }
        func verifyAnchors() throws {
            try intent.verifyParents(source: sourceParent, destination: parent)
            if let recovery {
                guard let expected = intent.recovery else { throw SafeFileOperations.conflict(recovery) }
                try expected.verify(at: recovery)
            }
        }
        try verifyAnchors()
        let staged = SafeFileOperations.exists(payload)
        if staged {
            try intent.stage.verify(at: stage)
            if !startsNewRestore { _ = try verifyPreparedRestore(payload, matching: intent.restoredSnapshot) }
        }
        if !SafeFileOperations.exists(retained) {
            guard staged else { throw SafeFileOperations.conflict(payload) }
            if move && SafeFileOperations.exists(source) { throw SafeFileOperations.conflict(source) }
            if !startsNewRestore, move, let quarantinedSource {
                try verifyQuarantine(quarantinedSource, at: quarantinedSource)
            }
            // Publish the intent before any rename. The retained inode and
            // prepared restore proof identify the state after an interruption.
            try persist()
            try verifyUnchangedDestination(checkCancellation: checkCancellation)
            try checkCancellation()
            try verifyAnchors()
            try renameExclusively(destination, to: retained)
        }
        guard try SafeFileOperations.snapshot(retained, rootName: destination.lastPathComponent,
                                               checkCancellation: checkCancellation) == previousSnapshot else {
            throw SafeFileOperations.conflict(retained)
        }
        if move, let original = quarantinedSource {
            if SafeFileOperations.exists(original) {
                guard !SafeFileOperations.exists(source) else { throw SafeFileOperations.conflict(source) }
                try verifyQuarantine(original, at: original)
                try verifyAnchors()
                try renameExclusively(original, to: source)
            }
            try verifyQuarantine(original, at: source)
        }
        if staged {
            try checkCancellation()
            try intent.stage.verify(at: stage)
            try verifyAnchors()
            try renameExclusively(payload, to: destination)
        }
        _ = try verifyPreparedRestore(destination, matching: intent.restoredSnapshot)
        if intent.stage.matchesOwnedDirectory(at: stage) { _ = rmdir(stage.path) }
    }

#if OPENCOMMANDER_NAS || targetEnvironment(macCatalyst)
    /// A later Undo can restore an earlier NTFS publication as a new inode.
    /// Keep both proofs: the earlier owned inode in the later quarantine and
    /// the newer exclusive creation at the public name.
    func recordNTFSRestoration(from later: FileUndoRecord, persist: () throws -> Void) throws {
        guard !completed, !destinationReverted, let previous = exclusivePublication,
              later.destinationReverted, later.source.path == destination.path,
              NASExclusiveCopy.isFSKitNTFS(destination.deletingLastPathComponent()),
              later.exclusivePublication?.moving == true, let retained = later.quarantinedSource,
              let stage = later.nasMoveRestoreStage else { return }
        let original = restoredNTFSPublication?.original ?? retained
        do {
            try NASExclusiveCopy.verifyPublicationOwnership(previous.stage, target: destination, plan: previous.plan,
                previousFingerprint: previous.previous, moving: previous.moving == true, observedDates: previous.observedDates,
                retainedNTFSTarget: original)
            if let restored = restoredNTFSPublication?.replacement {
                try NASExclusiveCopy.verifyPublicationOwnership(restored.stage, target: destination, plan: restored.plan,
                    previousFingerprint: nil, moving: false, observedDates: restored.observedDates, retainedNTFSTarget: retained)
            }
        } catch {
            // The earlier record can belong to a version replaced between the two moves.
            return
        }
        let restoration = try NASExclusiveCopy.verifiedNTFSSourceRestoration(
            URL(fileURLWithPath: stage, isDirectory: true), retained: retained, target: destination, check: {})
        let saved = restoredNTFSPublication
        restoredNTFSPublication = .init(original: original, replacement: restoration)
        do { try persist() }
        catch {
            restoredNTFSPublication = saved
            throw error
        }
    }
#endif

    func undo(move: Bool, checkCancellation: () throws -> Void = {}, didRestore: (() throws -> Void)? = nil,
              persistReplacementUndo: (() throws -> Void)? = nil) throws {
        if completed { try didRestore?(); return }
        try checkCancellation()
#if OPENCOMMANDER_NAS || targetEnvironment(macCatalyst)
        if hasExclusiveRenameStage {
            guard move else { throw SafeFileOperations.conflict(destination) }
            try undoExclusiveRename(checkCancellation: checkCancellation)
            try didRestore?()
            completed = true
            return
        }
        // A loopback NFS file can still serve a valid old snapshot while the
        // next rename acts on a newer object at the remote provider.
        if NASExclusiveCopy.isLoopbackNFS(destination.deletingLastPathComponent()) ||
            (move && NASExclusiveCopy.isLoopbackNFS(source.deletingLastPathComponent())) {
            throw NSError(domain: "OpenCommander.FileSafety", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: L10n.get("undo_external_sync_unverified")])
        }
#endif
        let fm = FileManager.default
        let targetParent = destination.deletingLastPathComponent()
        // The backup can reside on the missing destination volume itself.
        // Report an identity mismatch before trying its saved paths.
        try localReplacementUndo?.verifyParents(source: source.deletingLastPathComponent(), destination: targetParent)
        var exclusiveRestore: (parent: URL, privateExFAT: Bool)?
#if OPENCOMMANDER_NAS || targetEnvironment(macCatalyst)
        if replacedBackup != nil {
            let exFAT = NASExclusiveCopy.isExFAT(targetParent) && exclusivePublication != nil
            let journal = try exclusivePublication.map { try NASExclusiveCopy.inspect($0.stage) }
            if exFAT {
                guard let path = journal?.privateExFATJournalParent else { throw SafeFileOperations.conflict(destination) }
                exclusiveRestore = (URL(fileURLWithPath: path, isDirectory: true), true)
            } else if journal?.privateExFATJournalParent != nil || journal?.hasLoopbackNFSSource == true ||
                        NASExclusiveCopy.isSMB(targetParent) ||
                        (journal != nil && CommanderFileProperties.isLocalExt4(at: targetParent)) {
                exclusiveRestore = (targetParent, false)
            }
        }
#endif
        var backupInventory: [String: Data] = [:]
        let backupProof = try verifiedRecoverySnapshot(verifiedEntry: exclusiveRestore != nil && restorePublished != true ? { path, digest in
            guard backupInventory.count < 100_000, backupInventory[path] == nil else { throw SafeFileOperations.conflict(self.destination) }
            backupInventory[path] = digest
        } : nil, checkCancellation: checkCancellation)
        if let backupProof, backupSnapshot == nil { backupSnapshot = backupProof }
        if let backup = replacedBackup, let backupProof, let snapshot,
           !destinationReverted, providerIdentity != true, exclusivePublication == nil, exclusiveRestore == nil,
           let persistReplacementUndo, canResumeLocalReplacement(move: move) {
            try undoLocalReplacement(move: move, backup: backup, proof: backupProof, at: targetParent, previousSnapshot: snapshot,
                                     checkCancellation: checkCancellation, persist: persistReplacementUndo)
            try didRestore?()
            completed = true
            return
        }
        guard localReplacementUndo == nil else { throw SafeFileOperations.conflict(destination) }
        var stagedBackup: (directory: URL, payload: URL)?
        defer { if let stagedBackup { try? fm.removeItem(at: stagedBackup.directory) } }
        // Verify the copy of the backup before we move the public destination.
        // A change after reading the backup can never become a verified restore.
        if let backup = replacedBackup, let backupProof, restorePublished != true, exclusiveRestore == nil {
            try checkCancellation()
            let directory = targetParent.appendingPathComponent(".OpenCommanderTransfer-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let payload = directory.appendingPathComponent("previous", isDirectory: false)
            stagedBackup = (directory, payload)
            try copyVerifiedBackup(backup, proof: backupProof, to: payload, checkCancellation: checkCancellation)
        }
        if !destinationReverted {
#if OPENCOMMANDER_NAS || targetEnvironment(macCatalyst)
            let smbDeletion = move && deletionToSystemTrash == false && NASExclusiveCopy.isSMB(source.deletingLastPathComponent())
            var recoveryInventory: [String: Data] = [:]
            if smbDeletion {
                // Retain the exact leaf digests used by the matching History
                // proof. A second server read cannot authorize different bytes.
                try verifyUnchangedDestination(checkCancellation: checkCancellation, verifiedEntry: { path, digest in
                    guard recoveryInventory.count < 100_000, recoveryInventory[path] == nil else {
                        throw NASExclusiveCopy.Failure.unsupported
                    }
                    recoveryInventory[path] = digest
                })
            } else {
                try verifyUnchangedDestination(checkCancellation: checkCancellation)
            }
#else
            try verifyUnchangedDestination(checkCancellation: checkCancellation)
#endif
            try checkCancellation()
            #if OPENCOMMANDER_NAS || targetEnvironment(macCatalyst)
            var restoredNASMove = false
            let exFATSource = move && NASExclusiveCopy.isExFAT(source.deletingLastPathComponent())
            let ntfsSource = move && NASExclusiveCopy.isFSKitNTFS(source.deletingLastPathComponent())
            let nfsSource = try exclusivePublication.map {
                guard $0.moving == true else { return false }
                return try NASExclusiveCopy.inspect($0.stage).retainsLoopbackNFSSource
            } ?? false
            if smbDeletion {
                // Publish exclusively at the original name and retain the
                // deletion payload until the restored contents are verified.
                if nasMoveRestoreStage == nil {
                    guard !SafeFileOperations.exists(source) else { throw SafeFileOperations.conflict(source) }
                    nasMoveRestoreStage = try NASExclusiveCopy.create(source: destination, target: source,
                        journalParent: destination.deletingLastPathComponent(),
                        verifiedSourceInventory: recoveryInventory, check: checkCancellation).path
                }
                let state = try NASExclusiveCopy.resume(URL(fileURLWithPath: nasMoveRestoreStage!), control: {
                    do { try checkCancellation(); return .proceed } catch { return .pause }
                }, privateSMBDeletion: (recovery: destination, original: source, inventory: recoveryInventory))
                guard state == .completed else { throw CocoaError(.userCancelled) }
                restoredNASMove = true
            } else if move, let original = quarantinedSource,
               exFATSource || nfsSource || ntfsSource ||
                NASExclusiveCopy.isSMB(source.deletingLastPathComponent()) ||
                NASExclusiveCopy.isSMB(destination.deletingLastPathComponent()) {
                // New exclusive move receipts already verified portable content,
                // metadata, volume and original quarantine above. Legacy records
                // retain their stricter snapshot check across remounts.
                if exclusivePublication?.moving != true {
                    guard let quarantineSnapshot,
                          try SafeFileOperations.snapshot(original, checkCancellation: checkCancellation) == quarantineSnapshot else { throw SafeFileOperations.conflict(original) }
                }
                if nasMoveRestoreStage == nil {
                    var journalParent = source.deletingLastPathComponent()
                    if exFATSource {
                        guard let proof = exclusivePublication,
                              let path = try NASExclusiveCopy.inspect(proof.stage).privateExFATJournalParent else {
                            throw SafeFileOperations.conflict(source)
                        }
                        journalParent = URL(fileURLWithPath: path, isDirectory: true)
                    }
                    nasMoveRestoreStage = try NASExclusiveCopy.create(source: original, target: source,
                        journalParent: journalParent, privateExFATJournal: exFATSource).path
                    if ntfsSource { try persistReplacementUndo?() }
                }
                let state = try NASExclusiveCopy.resume(URL(fileURLWithPath: nasMoveRestoreStage!), control: {
                    do { try checkCancellation(); return .proceed } catch { return .pause }
                })
                guard state == .completed else { throw CocoaError(.userCancelled) }
                // The exclusive copy keeps both recovery versions and
                // refuses an occupied source name.
                try verifyUnchangedDestination(checkCancellation: checkCancellation)
                let recovery = destination.deletingLastPathComponent().appendingPathComponent(".OpenCommanderUndo-\(UUID().uuidString)", isDirectory: true)
                try fm.createDirectory(at: recovery, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                try fm.moveItem(at: destination, to: recovery.appendingPathComponent(destination.lastPathComponent))
                restoredNASMove = true
            }
            if restoredNASMove {
                destinationReverted = true
            }
            #endif
            if !destinationReverted {
            if move {
                if quarantinedSource == nil, replacedBackup == nil,
                   source.deletingLastPathComponent().standardizedFileURL == destination.deletingLastPathComponent().standardizedFileURL {
                    try SafeFileOperations.renameEntry(destination, to: source, checkCancellation: checkCancellation)
                } else {
                guard !SafeFileOperations.exists(source) else { throw SafeFileOperations.conflict(source) }
                if let original = quarantinedSource {
                    guard let quarantineSnapshot, try SafeFileOperations.snapshot(original, checkCancellation: checkCancellation) == quarantineSnapshot else { throw SafeFileOperations.conflict(original) }
                    let recovery = destination.deletingLastPathComponent().appendingPathComponent(".OpenCommanderUndo-\(UUID().uuidString)", isDirectory: true)
                    try fm.createDirectory(at: recovery, withIntermediateDirectories: false)
                    let retained = recovery.appendingPathComponent(destination.lastPathComponent)
                    try fm.moveItem(at: destination, to: retained)
                    do { try fm.moveItem(at: original, to: source) }
                    catch {
                        if !SafeFileOperations.exists(destination) { try? fm.moveItem(at: retained, to: destination) }
                        throw error
                    }
                } else { try fm.moveItem(at: destination, to: source) }
                }
            } else {
                // Retain the current version even if an external writer raced the snapshot.
                let recovery = destination.deletingLastPathComponent()
                    .appendingPathComponent(".OpenCommanderUndo-\(UUID().uuidString)", isDirectory: true)
                try fm.createDirectory(at: recovery, withIntermediateDirectories: false)
                try fm.moveItem(at: destination, to: recovery.appendingPathComponent(destination.lastPathComponent))
            }
            destinationReverted = true
            }
        }
        if let backup = replacedBackup, let backupProof {
            try checkCancellation()
            if restorePublished != true {
                #if OPENCOMMANDER_NAS || targetEnvironment(macCatalyst)
                if let exclusiveRestore {
                    let fingerprint = exclusivePublication?.previous
                    let stage: URL
                    if let saved = nasRestoreStage {
                        stage = URL(fileURLWithPath: saved, isDirectory: true)
                        let plan = try NASExclusiveCopy.inspect(stage)
                        guard plan.source == backup.path, plan.target == destination.path,
                              plan.entries.count == backupInventory.count, plan.entries.allSatisfy({ entry in
                            guard let expected = backupInventory[entry.path] else { return false }
                            return (entry.directory ? Data() : entry.digest) == expected
                        }), try fingerprint.map({ try NASExclusiveCopy.entryFingerprint(plan.entries) == $0 }) ?? true else {
                            throw SafeFileOperations.conflict(backup)
                        }
                    } else {
                        stage = try NASExclusiveCopy.create(source: backup, target: destination,
                            journalParent: exclusiveRestore.parent, privateExFATJournal: exclusiveRestore.privateExFAT,
                            verifiedSourceInventory: backupInventory, verifiedSourceFingerprint: fingerprint, check: checkCancellation)
                        nasRestoreStage = stage.path
                    }
                    let outcome = try NASExclusiveCopy.resume(stage, control: {
                        do { try checkCancellation(); return .proceed } catch { return .pause }
                    })
                    guard outcome == .completed else { throw CocoaError(.userCancelled) }
                    restorePublished = true
                }
                #endif
                if restorePublished != true {
                    guard let stagedBackup, !SafeFileOperations.exists(destination) else { throw SafeFileOperations.conflict(destination) }
                    try fm.moveItem(at: stagedBackup.payload, to: destination)
                    restorePublished = true
                }
            }
            guard try SafeFileOperations.snapshot(destination, rootName: backup.lastPathComponent, contentOnly: true,
                checkCancellation: checkCancellation) == backupProof else { throw SafeFileOperations.conflict(destination) }
        }
        try didRestore?()
        completed = true
    }
}
