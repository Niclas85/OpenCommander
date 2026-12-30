import Foundation
import MobileCoreServices
import UniformTypeIdentifiers
import ZIPFoundation
#if targetEnvironment(macCatalyst)
import Darwin
#endif

#if targetEnvironment(macCatalyst)
final class OnlineArchiveSnapshot: @unchecked Sendable {
    final class Use: @unchecked Sendable {
        private let snapshot: OnlineArchiveSnapshot
        fileprivate init(_ snapshot: OnlineArchiveSnapshot) { self.snapshot = snapshot }
        deinit { snapshot.releaseUse() }
    }

    let url: URL
    let location: String
    private let downloadDirectory: FileDropDestination
    private let lock = NSLock()
    private var retired = false
    private var uses = 0

    init?(url: URL, location: String) {
        guard let directory = FileDropDestination(url.deletingLastPathComponent()) else { return nil }
        self.url = url
        self.location = location
        downloadDirectory = directory
    }

    func retainUse() throws -> Use {
        lock.lock()
        defer { lock.unlock() }
        guard !retired else { throw CancellationError() }
        uses += 1
        return Use(self)
    }

    private func releaseUse() {
        lock.lock()
        uses -= 1
        let remove = retired && uses == 0
        lock.unlock()
        if remove { removeDownload() }
    }

    func retire() {
        lock.lock()
        let remove = !retired && uses == 0
        retired = true
        lock.unlock()
        if remove { removeDownload() }
    }

    func removeDownload() {
        if downloadDirectory.isCurrent { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    }
    deinit { removeDownload() }
}
#endif

class FileEntry: Hashable, Equatable {
    let url: URL
    private let _parent: FileEntry?
    let zipPath: String?
    let zipDirectory: Bool
    let zipSize: Int64
    let zipModified: Int64
    let isUpButton: Bool
    // Retain the original lazy provider for in-process drops: Catalyst may
    // substitute a serialized provider that represents folders as ZIP bytes.
    var dragProvider: NSItemProvider?
    private var listingSize: Int64?
    private var listingModified: Int64?
    private var listingDirectory: Bool?
    private var listingSymbolicLink: Bool?
    // Thumbnail requests must not turn a failed/unknown size into zero bytes.
    var thumbnailInputSize: Int64? { listingSize }
    private(set) var localVideoThumbnail = false
    private(set) var thumbnailCacheKey: NSString?
    private(set) var smbThumbnailGeneration: UUID?
    private(set) var thumbnailIsOnRemoteStorage = false
    private let entryName: String
    private let archiveName: Bool
    private let volumeRoot: Bool
    private let byteExactPath: Bool
#if targetEnvironment(macCatalyst)
    private(set) var onlineArchive: OnlineArchiveSnapshot?

    convenience init(onlineArchive: OnlineArchiveSnapshot) {
        self.init(url: onlineArchive.url, parent: nil, knownDirectory: false)
        self.onlineArchive = onlineArchive
    }
#endif

    func rememberVerifiedSMBThumbnailVersion(_ version: String) {
        thumbnailCacheKey = version as NSString
    }

    private func cacheListingMetadata(includeThumbnailKey: Bool, thumbnailIsOnRemoteStorage: Bool,
                                      smbThumbnailGeneration: UUID?) {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey])
        listingSize = values?.fileSize.map(Int64.init)
        listingModified = values?.contentModificationDate.map { Int64($0.timeIntervalSince1970 * 1000) }
        listingDirectory = values?.isDirectory
        listingSymbolicLink = values?.isSymbolicLink
        self.thumbnailIsOnRemoteStorage = thumbnailIsOnRemoteStorage
        if includeThumbnailKey, listingDirectory == false, listingSymbolicLink == false, let listingSize {
            let type = UTType(filenameExtension: url.pathExtension)
            if ThumbnailInputPolicy.permitsFileList(size: listingSize, isImage: type?.conforms(to: .image) == true,
                                                   isVideo: type?.conforms(to: .movie) == true,
                                                   isRemote: thumbnailIsOnRemoteStorage) {
                localVideoThumbnail = !thumbnailIsOnRemoteStorage && type?.conforms(to: .movie) == true
                thumbnailCacheKey = LocalThumbnailCacheKey.read(at: url, listedSize: listingSize, localVideo: localVideoThumbnail)
                self.smbThumbnailGeneration = smbThumbnailGeneration
            }
        }
    }

    var parent: FileEntry? {
        if let p = _parent { return p }
#if targetEnvironment(macCatalyst)
        if onlineArchive != nil { return nil }
#endif
        if zipPath != nil {
            // ZIP parent logic could be added here if needed
        }
        if url.path == "/" { return nil }
        return FileEntry(url: url.deletingLastPathComponent(), parent: nil)
    }


    init(url: URL, parent: FileEntry?, zipPath: String? = nil, zipDirectory: Bool = false, zipSize: Int64 = 0, zipModified: Int64 = 0, isUpButton: Bool = false, knownDirectory: Bool? = nil, localExt4: Bool? = nil) {
        self.url = url
        self._parent = parent
#if targetEnvironment(macCatalyst)
        self.onlineArchive = parent?.onlineArchive
#endif
        self.zipPath = zipPath
        self.zipDirectory = zipDirectory
        self.zipSize = zipSize
        self.zipModified = zipModified
        self.isUpButton = isUpButton
        self.listingDirectory = knownDirectory
#if os(macOS) || targetEnvironment(macCatalyst)
        byteExactPath = localExt4 ?? (parent?.byteExactPath == true ||
            (!url.path.utf8.allSatisfy { $0 < 128 } &&
                CommanderFileProperties.isLocalExt4(at: url.deletingLastPathComponent())))
#else
        byteExactPath = false
#endif
        volumeRoot = zipPath == nil && !isUpButton && url.path == "/"
        if isUpButton { entryName = ".." }
        else if let zipPath {
            let normalized = zipPath.hasSuffix("/") ? String(zipPath.dropLast()) : zipPath
            entryName = normalized.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? normalized
        } else { entryName = url.lastPathComponent }
#if targetEnvironment(macCatalyst)
        archiveName = CommanderNativeArchive.supports(entryName)
#else
        archiveName = entryName.lowercased().hasSuffix(".zip")
#endif
    }

    static func == (lhs: FileEntry, rhs: FileEntry) -> Bool {
        return lhs.key() == rhs.key()
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(key())
    }

    func key(standardizingForNavigation: Bool = false) -> String {
        // Foundation standardization decomposes Unicode. Preserve ext4
        // spellings even in the navigation key used to restore selection.
        let path = standardizingForNavigation && !byteExactPath ? url.standardizedFileURL.path : url.path
        let identity = byteExactPath && !path.utf8.allSatisfy({ $0 < 128 })
            ? "file-bytes:" + Data(path.utf8).base64EncodedString() : path
        if let zipPath {
            return identity + "!/" + zipPath
        }
        if isZipArchive() {
            return identity + "!/"
        }
        return identity
    }

    func name() -> String {
        if volumeRoot {
#if targetEnvironment(macCatalyst)
            return Self.systemVolumeName
#else
            return (try? url.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? "Macintosh HD"
#endif
        }
        return entryName
    }

#if targetEnvironment(macCatalyst)
    private static let systemVolumeName: String = {
        // Ask only the kernel for the local startup volume's name. Foundation's
        // volume property lookup can wait on an unrelated network mount.
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.volattr = ATTR_VOL_INFO | UInt32(ATTR_VOL_NAME)
        var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX) + 16)
        let name = buffer.withUnsafeMutableBytes { bytes -> String? in
            guard getattrlist("/", &attributes, bytes.baseAddress!, bytes.count, 0) == 0 else { return nil }
            let headerSize = MemoryLayout<UInt32>.size
            let reference = bytes.loadUnaligned(fromByteOffset: headerSize, as: attrreference_t.self)
            let start = headerSize + Int(reference.attr_dataoffset)
            let count = Int(reference.attr_length)
            guard start >= 0, count > 0, start <= bytes.count - count else { return nil }
            return String(bytes: bytes[start ..< start + count].prefix { $0 != 0 }, encoding: .utf8)
        }
        return name ?? "Macintosh HD"
    }()
#endif

    func mimeType() -> String {
        if isDirectoryLike() {
            return "resource/folder"
        }
        let ext = (zipPath != nil ? (name() as NSString).pathExtension : url.pathExtension).lowercased()
        return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }

    func isPhysical() -> Bool {
#if targetEnvironment(macCatalyst)
        if onlineArchive != nil { return false }
#endif
        return zipPath == nil
    }

    func isPhysicalDirectory() -> Bool {
        if zipPath != nil { return false }
        if let listingDirectory { return listingDirectory }
        return HostFileSystem.isDirectory(url)
    }

    func isZipArchive() -> Bool {
        return zipPath == nil && archiveName && !isPhysicalDirectory()
    }

    func isZipEntry() -> Bool {
        return zipPath != nil
    }

    func isDirectoryLike() -> Bool {
        return isUpButton || isPhysicalDirectory() || isZipArchive() || (zipPath != nil && zipDirectory)
    }

    /// Archives open in the pane; macOS application packages keep their assigned app.
    func opensInPaneByDefault() -> Bool {
#if targetEnvironment(macCatalyst)
        if zipPath != nil { return zipDirectory }
        if isZipArchive() { return true }
        return isPhysicalDirectory() &&
            (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) != true
#else
        return isDirectoryLike()
#endif
    }

    func canWriteDirectory() -> Bool {
        isPhysicalDirectory() && Self.allowsWriting(to: url)
    }

    var directoryWriteDenialMessage: String {
        if isPhysicalDirectory() && CommanderFileProperties.isReadOnlyFileSystem(at: url) {
            return L10n.get("mobile_error_readonly")
        }
        return L10n.get("target_not_writable")
    }

    static func allowsWriting(to url: URL) -> Bool {
        if (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true {
            return false
        }
        return FileManager.default.isWritableFile(atPath: url.path)
    }
    /// Cached shape only: do not stat FileProvider/network paths on mouse moves.
    var isListedPhysicalDirectory: Bool { zipPath == nil && listingDirectory == true }
    var offersCloudMenu: Bool { isPhysical() && !isUpButton && listingSymbolicLink == false }
    var offersDirectoryDrop: Bool { isListedPhysicalDirectory || (zipPath == nil && isUpButton) }

    func displayPath() -> String {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
#if targetEnvironment(macCatalyst)
        let virtualDocumentsRoot = false
#else
        let virtualDocumentsRoot = true
#endif
        let path = FilePathPresentation.path(for: url, documents: documents, virtualDocumentsRoot: virtualDocumentsRoot)
#if targetEnvironment(macCatalyst)
        let physicalPath = onlineArchive?.location ?? path
#else
        let physicalPath = path
#endif
        if let zipPath = zipPath {
            return physicalPath + "!/" + zipPath
        }
        if isZipArchive() {
            return physicalPath + "!/"
        }
        return physicalPath
    }

    func size() -> Int64 {
        if let _ = zipPath {
            return zipSize
        }
        if let listingSize { return listingSize }
        do {
            let attr = try FileManager.default.attributesOfItem(atPath: url.path)
            return attr[.size] as? Int64 ?? 0
        } catch {
            return 0
        }
    }

    func modified() -> Int64 {
        if let _ = zipPath {
            return zipModified
        }
        if let listingModified { return listingModified }
        do {
            let attr = try FileManager.default.attributesOfItem(atPath: url.path)
            if let date = attr[.modificationDate] as? Date {
                return Int64(date.timeIntervalSince1970 * 1000)
            }
        } catch {}
        return 0
    }

    func children(directoriesOnly: Bool) -> [FileEntry] {
        // Compatibility for non-UI callers. The browser uses readChildren and
        // presents failures instead of turning them into an empty directory.
        do { return try readChildren(directoriesOnly: directoriesOnly) }
        catch { return [] }
    }

    func readChildren(directoriesOnly: Bool) throws -> [FileEntry] {
        if isZipArchive() || isZipEntry() {
#if targetEnvironment(macCatalyst)
            let use = try onlineArchive?.retainUse()
            defer { withExtendedLifetime(use) {} }
#endif
            return try zipChildren(directoriesOnly: directoriesOnly)
        }
        
        var entries: [FileEntry] = []
        let showHidden = UserDefaults.commander.bool(forKey: "show_hidden_files")
        let urls: [URL]
#if os(macOS) || targetEnvironment(macCatalyst)
        let localExt4 = CommanderFileProperties.isLocalExt4(at: url)
        if localExt4, let local = try NativeDirectoryContents.localBrowserChildren(of: url) {
            urls = showHidden ? local : local.filter { !$0.lastPathComponent.hasPrefix(".") }
        } else if showHidden, !HostFileSystem.isCloudStorage(url),
                  let local = try NativeDirectoryContents.localBrowserChildren(of: url) {
            urls = local
        } else {
            urls = try HostFileSystem.directoryContents(at: url, showHidden: showHidden)
        }
#else
        let localExt4 = false
        urls = try HostFileSystem.directoryContents(at: url, showHidden: showHidden)
#endif
        // Directly opened roots are not children of a previous listing, so
        // their metadata cache starts empty. A successful enumeration proves
        // the root is a directory, including when it contains no children.
        // Drop proposals can now recognize it without blocking filesystem I/O.
        listingDirectory = true
        var thumbnailIsOnRemoteStorage = false
        var smbThumbnailGeneration: UUID?
        if !directoriesOnly {
            thumbnailIsOnRemoteStorage = (try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == false
#if targetEnvironment(macCatalyst)
            thumbnailIsOnRemoteStorage = thumbnailIsOnRemoteStorage || HostFileSystem.isCloudStorage(url)
            if NASExclusiveCopy.smbMountRoot(at: url) != nil {
                thumbnailIsOnRemoteStorage = true
                smbThumbnailGeneration = UUID()
            }
#endif
        }
        for childUrl in urls {
            let entry = FileEntry(url: childUrl, parent: self, localExt4: localExt4)
            entry.cacheListingMetadata(includeThumbnailKey: !directoriesOnly,
                                       thumbnailIsOnRemoteStorage: thumbnailIsOnRemoteStorage,
                                       smbThumbnailGeneration: smbThumbnailGeneration)
            if directoriesOnly && !entry.isDirectoryLike() {
                continue
            }
            entries.append(entry)
        }
        
        // Sort like Android: directories first, then alphabetically
        entries.sort { a, b in
            if a.isDirectoryLike() && !b.isDirectoryLike() { return true }
            if !a.isDirectoryLike() && b.isDirectoryLike() { return false }
            return a.name().localizedStandardCompare(b.name()) == .orderedAscending
        }
        return entries
    }

    func contentBytes() -> Int64 {
        if isZipEntry() || isZipArchive() {
            // Synthetic archive folders have a listing size of zero, not zero
            // contents. Re-read bounded metadata; failures remain unknown.
            return (try? archiveProperties().size) ?? -2
        }
        if !isPhysicalDirectory() { return size() }
        return (try? BoundedFolderSize.bytes(at: url, excludingRecovery: true)) ?? -2
    }

    func materializedURLForOpening(sourceURL: URL? = nil, checkCancellation: () throws -> Void = {},
                                   temporaryRoot: ((URL) -> Void)? = nil) throws -> URL {
        try checkCancellation()
        let sourceURL = sourceURL ?? url
        guard let zipPath else { return sourceURL }
#if targetEnvironment(macCatalyst)
        let use = try onlineArchive?.retainUse()
        defer { withExtendedLifetime(use) {} }
        if sourceURL.pathExtension.lowercased() != "zip" {
            guard !zipDirectory else { throw CocoaError(.fileReadUnsupportedScheme) }
            let parent = FileManager.default.temporaryDirectory.appendingPathComponent("OpenCommanderPreview", isDirectory: true)
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let root = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try CommanderNativeArchive.extract(sourceURL, prefixes: [zipPath], to: root,
                maximumBytes: SafeArchiveLimits.maximumPreviewBytes, checkCancellation: checkCancellation)
            temporaryRoot?(root)
            return root.appendingPathComponent(zipPath)
        }
        _ = try CommanderNativeArchive.members(sourceURL, checkCancellation: checkCancellation)
#endif
        guard !zipDirectory, let archive = Archive(url: sourceURL, accessMode: .read),
              let item = try archive.first(where: {
                  try checkCancellation()
                  return $0.path == zipPath
              }) else {
            throw NSError(domain: "OpenCommander", code: 2, userInfo: [NSLocalizedDescriptionKey: "ZIP entry is unavailable"])
        }
        var limits = SafeArchiveLimits()
        try limits.include(path: item.path, size: UInt64(item.uncompressedSize), symbolicLink: item.type == .symlink)
        guard item.uncompressedSize <= SafeArchiveLimits.maximumPreviewBytes else { throw CocoaError(.fileReadTooLarge) }
        let outputDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenCommanderPreview", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let output = outputDirectory.appendingPathComponent(name())
        do {
            guard FileManager.default.createFile(atPath: output.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            let handle = try FileHandle(forWritingTo: output)
            defer { try? handle.close() }
            var written: UInt64 = 0
            let checksum = try archive.extract(item) { data in
                try checkCancellation()
                guard UInt64(data.count) <= item.uncompressedSize - written else { throw CocoaError(.fileReadCorruptFile) }
                written += UInt64(data.count)
                try handle.write(contentsOf: data)
            }
            try checkCancellation()
            guard checksum == item.checksum, written == item.uncompressedSize else { throw CocoaError(.fileReadCorruptFile) }
            temporaryRoot?(outputDirectory)
            return output
        } catch {
            try? FileManager.default.removeItem(at: outputDirectory)
            throw error
        }
    }

    func archiveProperties() throws -> CommanderArchiveProperties {
        guard zipPath != nil || isZipArchive() else { throw CocoaError(.fileReadUnsupportedScheme) }
#if targetEnvironment(macCatalyst)
        let use = try onlineArchive?.retainUse()
        defer { withExtendedLifetime(use) {} }
#endif
        let selectedPath = zipPath ?? ""
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        func zipMembers() throws -> [CommanderArchiveProperties.Member] {
            var members: [CommanderArchiveProperties.Member] = []
#if targetEnvironment(macCatalyst)
            _ = try CommanderNativeArchive.members(url, checkCancellation: {
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw CocoaError(.userCancelled) }
            })
#endif
            let archive = try Archive(url: url, accessMode: .read, pathEncoding: nil)
            for item in archive {
                guard members.count < 100_000, ProcessInfo.processInfo.systemUptime < deadline,
                      item.uncompressedSize <= UInt64(Int64.max), item.compressedSize <= UInt64(Int64.max) else {
                    throw CocoaError(.fileReadTooLarge)
                }
                members.append(.init(path: item.path, directory: item.type == .directory,
                    size: Int64(item.uncompressedSize), compressed: Int64(item.compressedSize),
                    modified: item.fileAttributes[.modificationDate] as? Date))
            }
            return members
        }
        let members: [CommanderArchiveProperties.Member]
#if targetEnvironment(macCatalyst)
        if url.pathExtension.lowercased() != "zip" {
            members = try CommanderNativeArchive.members(url, checkCancellation: {
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw CocoaError(.userCancelled) }
            }).map {
                .init(path: $0.path, directory: $0.directory, size: $0.size, compressed: nil,
                      modified: $0.modified > 0 ? Date(timeIntervalSince1970: Double($0.modified) / 1000) : nil)
            }
        } else {
            members = try zipMembers()
        }
#else
        members = try zipMembers()
#endif
        return try CommanderArchiveProperties(member: selectedPath, directory: zipPath == nil || zipDirectory, members: members,
            wallClockTimestamp: url.pathExtension.lowercased() == "zip")
    }

    private func zipChildren(directoriesOnly: Bool) throws -> [FileEntry] {
        let members: [(path: String, directory: Bool, size: Int64, modified: Int64, symbolic: Bool)]
#if targetEnvironment(macCatalyst)
        if url.pathExtension.lowercased() != "zip" {
            members = try CommanderNativeArchive.members(url).map { ($0.path, $0.directory, $0.size, $0.modified, false) }
        } else {
            // ZIPFoundation silently skips some unsupported/encrypted entries.
            // Validate the complete native header set before presenting a
            // misleading empty/partial listing or offering an export.
            _ = try CommanderNativeArchive.members(url)
            let archive = try Archive(url: url, accessMode: .read, pathEncoding: nil)
            members = archive.map { ($0.path, $0.type == .directory, Int64($0.uncompressedSize), Int64((($0.fileAttributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) * 1000), $0.type == .symlink) }
        }
#else
        let archive = try Archive(url: url, accessMode: .read, pathEncoding: nil)
        members = archive.map { ($0.path, $0.type == .directory, Int64($0.uncompressedSize), Int64((($0.fileAttributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) * 1000), $0.type == .symlink) }
#endif
        var base = zipPath ?? ""
        if !base.isEmpty && !base.hasSuffix("/") { base += "/" }

        struct ZipChild {
            var isDirectory: Bool
            var size: Int64
            var modified: Int64
        }
        var children: [String: ZipChild] = [:]
        var limits = SafeArchiveLimits()
        let hidden = UserDefaults.commander.bool(forKey: "show_hidden_files")
        for item in members {
            try limits.include(path: item.path, size: UInt64(item.size), symbolicLink: item.symbolic)
            guard item.path.hasPrefix(base) else { continue }
            let remainder = String(item.path.dropFirst(base.count))
            guard !remainder.isEmpty else { continue }
            let parts = remainder.split(separator: "/", omittingEmptySubsequences: true)
            guard let first = parts.first else { continue }
            let childName = String(first)
            guard hidden || !childName.hasPrefix(".") else { continue }
            let childPath = base + childName
            let directory = parts.count > 1 || item.directory || remainder.hasSuffix("/")
            let childSize = directory ? 0 : item.size
            if var existing = children[childName] {
                existing.isDirectory = existing.isDirectory || directory
                existing.size = max(existing.size, childSize)
                children[childName] = existing
            } else {
                children[childName] = ZipChild(isDirectory: directory, size: childSize,
                    modified: item.modified)
            }
            _ = childPath
        }

        return children.compactMap { name, child in
            if directoriesOnly && !child.isDirectory { return nil }
            return FileEntry(
                url: url,
                parent: self,
                zipPath: base + name + (child.isDirectory ? "/" : ""),
                zipDirectory: child.isDirectory,
                zipSize: child.size,
                zipModified: child.modified
            )
        }.sorted { a, b in
            if a.isDirectoryLike() != b.isDirectoryLike() { return a.isDirectoryLike() }
            return a.name().localizedStandardCompare(b.name()) == .orderedAscending
        }
    }
}
