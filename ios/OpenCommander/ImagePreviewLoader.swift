import Foundation
import ImageIO
import AVFoundation
import UniformTypeIdentifiers
import Darwin

/// Read only the known text size, up to one byte beyond the display limit.
enum BoundedTextPreviewLoader {
    static let maximumBytes = 2 * 1024 * 1024
    enum Content { case text(String, truncated: Bool), unsupported }

    static func isCandidate(_ url: URL) -> Bool {
        let extensions: Set<String> = ["txt", "md", "markdown", "log", "csv", "tsv", "json", "xml", "yaml", "yml", "toml", "ini", "conf", "cfg", "swift", "py", "js", "ts", "css", "html", "htm", "sh", "c", "h", "cpp", "java", "kt", "rs", "sql", "bin", "dat"]
        let ext = url.pathExtension.lowercased()
        if ext.isEmpty || extensions.contains(ext) { return true }
        guard let type = UTType(filenameExtension: ext) else { return true }
        return type.isDynamic || type == .text || type.conforms(to: .plainText)
    }

    static func load(at url: URL, checkCancellation: () throws -> Void = {}) throws -> Content {
        try checkCancellation()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard attributes.st_mode & S_IFMT == S_IFREG, attributes.st_size >= 0 else { return .unsupported }
        let size = Int(min(attributes.st_size, off_t(maximumBytes + 1)))
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while bytes.count < size {
            try checkCancellation()
            let count = read(descriptor, &buffer, min(buffer.count, size - bytes.count))
            if count < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard count > 0 else { return .unsupported }
            bytes.append(contentsOf: buffer.prefix(count))
        }
        try checkCancellation()
        guard fstat(descriptor, &attributes) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard min(attributes.st_size, off_t(maximumBytes + 1)) == size else { return .unsupported }
        let truncated = bytes.count > maximumBytes
        let lookahead = truncated ? bytes.last : nil
        bytes = bytes.prefix(maximumBytes)
        guard !bytes.contains(0) else { return .unsupported }
        // A valid multibyte character may straddle the byte limit. Only trim
        // a prefix that can still form a valid character with the byte read
        // past the limit. The decoder also rejects overlong and out-of-range
        // sequences. Padding validates the prefix without reading further.
        if let text = String(data: bytes, encoding: .utf8) {
            return .text(text, truncated: truncated)
        }
        guard let lookahead, !bytes.isEmpty else { return .unsupported }
        for trim in 1...min(3, bytes.count) {
            var character = Array(bytes.suffix(trim))
            let lead = character[0]
            let expected = (0xC2...0xDF).contains(lead) ? 2 : (0xE0...0xEF).contains(lead) ? 3 : (0xF0...0xF4).contains(lead) ? 4 : 0
            guard expected > trim else { continue }
            character.append(lookahead)
            character.append(contentsOf: repeatElement(0x80, count: expected - character.count))
            guard String(bytes: character, encoding: .utf8) != nil else { continue }
            if let text = String(data: bytes.dropLast(trim), encoding: .utf8) {
                return .text(text, truncated: true)
            }
        }
        return .unsupported
    }
}

enum MediaPlaybackPolicy {
    static func seekTime(fraction: Double, duration: Double) -> Double? {
        guard fraction.isFinite, duration.isFinite, duration > 0 else { return nil }
        return min(1, max(0, fraction)) * duration
    }

    static func timeLabel(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int32.max) else { return "–:––" }
        let total = Int(seconds)
        let minutes = String(format: "%02d:%02d", total / 60 % 60, total % 60)
        return total < 3600 ? minutes : "\(total / 3600):" + minutes
    }

    static func shouldRestart(position: Double, duration: Double) -> Bool {
        guard position.isFinite, duration.isFinite, position >= 0, duration > 0 else { return false }
        return position >= duration - min(0.05, duration * 0.01)
    }
}

enum LocalVideoThumbnail {
    static func frame(at url: URL) async -> CGImage? {
        guard url.isFileURL, !Task.isCancelled else { return nil }
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 96, height: 96)
        return await withTaskCancellationHandler {
            let duration = (try? await asset.load(.duration))?.seconds ?? 0
            let sample = min(3, max(0, duration * 0.1))
            for seconds in [sample, 0] {
                guard !Task.isCancelled else { return nil }
                if let frame = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)) {
                    return frame.image
                }
            }
            return nil
        } onCancel: {
            generator.cancelAllCGImageGeneration()
        }
    }
}

enum ThumbnailInputPolicy {
    static let maximumBytes: Int64 = 32 * 1024 * 1024
    static func permits(size: Int64) -> Bool { size >= 0 && size <= maximumBytes }

    static func permitsFileList(size: Int64, isImage: Bool, isVideo: Bool, isRemote: Bool) -> Bool {
        // Only the local video path reads individual frames without a snapshot.
        if isVideo { return !isRemote && size > 0 }
        return isImage && permits(size: size)
    }
}

enum LocalThumbnailCacheKey {
    // A replacement can retain the original name, length and modification time.
    // Include filesystem identity and change time without opening the image.
    static func read(at url: URL, listedSize: Int64, localVideo: Bool = false) -> NSString? {
        var info = stat()
        guard url.isFileURL, lstat(url.path, &info) == 0, info.st_size == listedSize else { return nil }
        return key(for: info, at: url, localVideo: localVideo)
    }

    static func key(for info: stat, at url: URL, localVideo: Bool = false) -> NSString? {
        guard info.st_mode & S_IFMT == S_IFREG, info.st_ino != 0,
              localVideo ? (info.st_size > 0 && info.st_flags & UInt32(SF_DATALESS) == 0)
                         : ThumbnailInputPolicy.permits(size: info.st_size) else { return nil }
        let identity = "\(info.st_dev):\(info.st_ino):\(info.st_size)"
        let modified = "\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec)"
        let changed = "\(info.st_ctimespec.tv_sec):\(info.st_ctimespec.tv_nsec)"
        let created = "\(info.st_birthtimespec.tv_sec):\(info.st_birthtimespec.tv_nsec)"
        return "\(identity):\(created):\(modified):\(changed):\(url.path)" as NSString
    }

    static func sameFileIdentity(_ first: String, _ second: String) -> Bool {
        // Device, inode, length and birth time precede changing timestamps.
        first.split(separator: ":", maxSplits: 5).prefix(5)
            .elementsEqual(second.split(separator: ":", maxSplits: 5).prefix(5))
    }
}

/// History previews are passive: no remote adapter, symlink traversal, or
/// placeholder materialization merely because a History card is visible.
enum HistoryThumbnailInput {
    static func candidates(source: URL, destination: URL) -> [URL] {
        guard source.isFileURL, destination.isFileURL,
              [source, destination].contains(where: { url in
                  guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
                  return type.conforms(to: .image) || type.conforms(to: .movie)
              }) else { return [] }
        return source == destination ? [destination] : [destination, source]
    }
    // Call only off the main thread; even NAS metadata can wait for the server.
    static func isMaterializedRegularFile(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_flags & UInt32(SF_DATALESS) == 0,
              ThumbnailInputPolicy.permits(size: info.st_size) else { return false }
        guard let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]) else { return false }
        return values.isUbiquitousItem != true || [.current, .downloaded].contains(values.ubiquitousItemDownloadingStatus)
    }
}

/// Only roots just created by archive materialization may be registered. Never
/// discover/delete old caches or infer ownership from a provider's source URL.
final class PreviewTemporaryFiles: @unchecked Sendable {
    private let lock = NSLock()
    private var roots = Set<URL>()
    func retainCreatedRoot(_ root: URL) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("OpenCommanderPreview")
        guard root.isFileURL, UUID(uuidString: root.lastPathComponent) != nil,
              root.deletingLastPathComponent().pathComponents.filter({ $0 != "/" }) == base.pathComponents.filter({ $0 != "/" }) else { return }
        lock.lock(); roots.insert(root); lock.unlock()
    }
    deinit { for root in roots { try? FileManager.default.removeItem(at: root) } }
}

enum ImagePreviewLoader {
    static let maximumBytes = 128 * 1024 * 1024
    static let maximumDecodedDimension = 4096
    enum PreviewError: Error, Equatable {
        case invalidImage
        case tooLarge
        case unsupportedFile
    }
    private static func preflightSourceSize(_ url: URL, limit: Int = maximumBytes) throws {
        // Metadata only: refuse known oversized File Provider placeholders
        // before coordinated reading can request hydration of their body.
        var fresh = url; fresh.removeAllCachedResourceValues()
        if let size = try fresh.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > limit {
            throw PreviewError.tooLarge
        }
    }

    /// Take a bounded copy of the listed version. Quick Look never receives
    /// the remote pathname, which can change or grow during decoding.
    static func mountedThumbnailSnapshot(at url: URL, listedSize: Int64, version: String,
                                         bypassReadCache: Bool = false,
                                         retainedBy resources: PreviewTemporaryFiles) throws -> URL {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        guard LocalThumbnailCacheKey.read(at: url, listedSize: listedSize) as String? == version else {
            throw PreviewError.unsupportedFile
        }
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var bytes: Result<Data, Error>?
        coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { coordinatedURL in
            bytes = Result {
                try Task.checkCancellation()
                let fd = open(coordinatedURL.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
                guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                defer { close(fd) }
                if bypassReadCache, fcntl(fd, F_NOCACHE, 1) != 0 {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                var info = stat()
                guard fstat(fd, &info) == 0, LocalThumbnailCacheKey.key(for: info, at: url) as String? == version else {
                    throw PreviewError.unsupportedFile
                }
                let data = try snapshotBytes(descriptor: fd, size: Int(listedSize))
                guard fstat(fd, &info) == 0, LocalThumbnailCacheKey.key(for: info, at: url) as String? == version,
                      data.count == listedSize,
                      LocalThumbnailCacheKey.read(at: url, listedSize: listedSize) as String? == version else {
                    throw PreviewError.unsupportedFile
                }
                return data
            }
        }
        if let coordinationError { throw coordinationError }
        guard let bytes else { throw CocoaError(.fileReadUnknown) }
        let data = try bytes.get()
        try Task.checkCancellation()
        return try writeSnapshot(data, filename: url.lastPathComponent, temporaryRoot: resources.retainCreatedRoot)
    }

    static func smbThumbnailSnapshot(at url: URL, listedSize: Int64, listedVersion: String,
                                     retainedBy resources: PreviewTemporaryFiles) throws -> (url: URL, version: String) {
        // SMB can refresh the pathname timestamps during open. Retry just
        // this row, with the same file identity and the newly observed version.
        for attempt in 0..<3 {
            try Task.checkCancellation()
            guard let current = LocalThumbnailCacheKey.read(at: url, listedSize: listedSize) as String?,
                  LocalThumbnailCacheKey.sameFileIdentity(listedVersion, current) else { break }
            do {
                let snapshot = try mountedThumbnailSnapshot(at: url, listedSize: listedSize, version: current,
                                                            bypassReadCache: true, retainedBy: resources)
                return (snapshot, current)
            } catch PreviewError.unsupportedFile where attempt < 2 {
                Thread.sleep(forTimeInterval: 0.08)
            }
        }
        throw PreviewError.unsupportedFile
    }

    /// Quick Look receives an immutable owned snapshot, not an unbounded
    /// provider/source URL that can grow after metadata inspection.
    static func vectorSnapshot(at url: URL, coordinator: NSFileCoordinator,
                               checkCancellation: () throws -> Void = Task.checkCancellation,
                               temporaryRoot: (URL) -> Void) throws -> URL {
        try checkCancellation()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try preflightSourceSize(url)
        var error: NSError?
        var bytes: Result<Data, Error>?
        coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { coordinatedURL in
            bytes = Result { try boundedData(at: coordinatedURL, checkCancellation: checkCancellation) }
        }
        if let error { throw error }
        guard let bytes else { throw CocoaError(.fileReadUnknown) }
        let data = try bytes.get()
        try checkCancellation()
        return try writeSnapshot(data, filename: "Preview.svg", temporaryRoot: temporaryRoot)
    }

    private static func writeSnapshot(_ data: Data, filename: String, temporaryRoot: (URL) -> Void) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OpenCommanderPreview")
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        temporaryRoot(root)
        let snapshot = root.appendingPathComponent(filename)
        try data.write(to: snapshot, options: .atomic)
        return snapshot
    }

    /// Open nonblocking so a FIFO cannot hang the preview worker. For regular
    /// files, read the observed size and recheck it without probing past EOF.
    static func boundedData(at url: URL, limit: Int = maximumBytes,
                            checkCancellation: () throws -> Void = Task.checkCancellation) throws -> Data {
        precondition(limit >= 0 && limit < Int.max)
        try checkCancellation()
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard attributes.st_mode & S_IFMT == S_IFREG, attributes.st_size >= 0 else { throw PreviewError.unsupportedFile }
        guard attributes.st_size <= limit else { throw PreviewError.tooLarge }
        let size = Int(attributes.st_size)
        let data = try snapshotBytes(descriptor: descriptor, size: size, checkCancellation: checkCancellation)
        guard fstat(descriptor, &attributes) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard attributes.st_size <= limit else { throw PreviewError.tooLarge }
        guard attributes.st_size == size else { throw PreviewError.unsupportedFile }
        return data
    }

    private static func snapshotBytes(descriptor: Int32, size: Int,
                                      checkCancellation: () throws -> Void = Task.checkCancellation) throws -> Data {
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while bytes.count < size {
            try checkCancellation()
            let count = read(descriptor, &buffer, min(buffer.count, size - bytes.count))
            if count < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard count > 0 else { throw PreviewError.unsupportedFile }
            bytes.append(contentsOf: buffer.prefix(count))
        }
        try checkCancellation()
        return bytes
    }

    /// Decode inside coordinated read access so File Providers can download an
    /// online-only file first. Reading Data preserves filesystem/provider errors
    /// which ImageIO's URL initializer otherwise turns into an unexplained nil.
    static func load(at url: URL, maximumPixelSize: Int,
                     coordinator: NSFileCoordinator = NSFileCoordinator(),
                     preflightSource: Bool = true,
                     byteLimit: Int = maximumBytes,
                     checkCancellation: () throws -> Void = Task.checkCancellation,
                     prepareURL: (URL) throws -> URL = { $0 }) throws -> CGImage {
        try checkCancellation()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if preflightSource { try preflightSourceSize(url, limit: byteLimit) }
        var coordinationError: NSError?
        var result: Result<CGImage, Error>?
        coordinator.coordinate(readingItemAt: url, options: .withoutChanges,
                               error: &coordinationError) { coordinatedURL in
            result = Result {
                try checkCancellation()
                let readableURL = try prepareURL(coordinatedURL)
                let data = try boundedData(at: readableURL, limit: byteLimit, checkCancellation: checkCancellation)
                guard let source = CGImageSourceCreateWithData(data as CFData, [
                    kCGImageSourceShouldCache: false
                ] as CFDictionary),
                let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: min(maximumDecodedDimension, max(1, maximumPixelSize))
                ] as CFDictionary) else { throw PreviewError.invalidImage }
                try checkCancellation()
                return image
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    static func loadThumbnail(at url: URL,
                              prepareURL: @escaping @Sendable (URL) throws -> URL = { $0 }) async throws -> CGImage {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .utility) {
            try load(at: url, maximumPixelSize: 64, byteLimit: Int(ThumbnailInputPolicy.maximumBytes), prepareURL: prepareURL)
        }
        let image = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
        try Task.checkCancellation()
        return image
    }
}

/// A slot stays occupied until the cancelled request has exited.
@MainActor final class ThumbnailWorkQueue {
    static let online = ThumbnailWorkQueue()
    private static let localFileList = ThumbnailWorkQueue()

    static func fileList(isRemote: Bool) -> ThumbnailWorkQueue {
        isRemote ? online : localFileList
    }
    private var waiting: [(id: UUID, configuration: String?, isMountedRemote: Bool, work: () async -> Void)] = []
    private var active: [UUID: Task<Void, Never>] = [:]
    private var activeConfigurations = Set<String>()
    private var mountedRemoteActive = false

    func enqueue(_ id: UUID, configuration: String? = nil, isMountedRemote: Bool = false,
                 work: @escaping () async -> Void) {
        waiting.append((id, configuration, isMountedRemote, work))
        pump()
    }

    func cancel(_ id: UUID) {
        waiting.removeAll { $0.id == id }
        active[id]?.cancel()
    }

    private func pump() {
        // rclone serializes commands for one configuration. Interleaving two
        // thumbnails makes their metadata checks and downloads compete for
        // the same lease and consume each other's deadlines.
        // Mounted reads may block inside the kernel even after cancellation.
        // Reserve capacity for direct cloud thumbnails across all mounts.
        while active.count < 2, let index = waiting.firstIndex(where: {
            (!$0.isMountedRemote || !mountedRemoteActive) &&
                ($0.configuration.map { !activeConfigurations.contains($0) } ?? true)
        }) {
            let (id, configuration, isMountedRemote, work) = waiting.remove(at: index)
            if let configuration { activeConfigurations.insert(configuration) }
            if isMountedRemote { mountedRemoteActive = true }
            active[id] = Task {
                if !Task.isCancelled { await work() }
                active.removeValue(forKey: id)
                if let configuration { activeConfigurations.remove(configuration) }
                if isMountedRemote { mountedRemoteActive = false }
                pump()
            }
        }
    }
}
