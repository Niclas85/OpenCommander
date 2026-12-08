#if os(macOS) || targetEnvironment(macCatalyst)
import Foundation
import Darwin
import CryptoKit

/// Receipts cover individual, revision-checked files in the private payload.
/// The complete folder is still checked against the provider before publishing.
@MainActor final class CloudFolderDownloadCheckpoint: CloudFolderDownloadStaging {
    private struct FileData: Codable, Equatable, Sendable {
        let bytes: Int64
        let digest: String
    }
    private struct Receipt: Codable {
        let path: String
        let version: String
        let file: FileData
    }
    private struct ReadingReceipt: Codable, Equatable {
        var bytes: Int64 = 0
        var files: Int = 0
    }
    private static let readingReceiptName = "verified-reading-progress.json"
    let payload: URL
    private let directory: CommanderPrivateStore
    private let receipts: CommanderPrivateStore
    private let versions: [String: String]
    private let matchingNativeCopy: Bool
    private var content: [String: String] = [:]
    private var reading = ReadingReceipt()
    private var publishedReading: ReadingReceipt?

    init(container: URL, store: CommanderPrivateStore, versions: [String: String], matchingNativeCopy: Bool = false) throws {
        self.versions = versions
        self.matchingNativeCopy = matchingNativeCopy
        payload = container.appendingPathComponent("payload")
        directory = store
        let receiptsRoot = container.appendingPathComponent("downloaded-files")
        if !SafeFileOperations.exists(receiptsRoot), SafeFileOperations.exists(payload) {
            // An earlier format had no per-file proof for this private payload.
            try FileManager.default.removeItem(at: payload)
        }
        receipts = try CommanderPrivateStore(receiptsRoot)
        publishedReading = try? Self.readingReceipt(from: store)
    }

    func verifyVersion(_ item: OneDriveItem, path: String, providerID: String) throws -> String {
        guard let expected = versions[path], let revision = item.eTag else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let actual = try CommanderReadOnlySnapshot.entryVersion(item, revision: revision, providerID: providerID)
        if actual != expected {
            guard matchingNativeCopy, providerID == item.id,
                  try CommanderReadOnlySnapshot.matchesUncalculatedNativeDirectorySize(expected, item: item, revision: revision) else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
        }
        return revision
    }

    func visitDirectory(_ url: URL, path: String) throws {
        try directory.validateRoot()
        var info = stat()
        if lstat(url.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
        } else {
            guard errno == ENOENT else { throw CloudConnection.failure("cloud_undo_changed") }
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            try Self.syncDirectory(url.deletingLastPathComponent())
        }
        content[path] = "directory"
    }

    private func receiptName(_ path: String) -> String {
        SHA256.hash(data: Data(path.precomposedStringWithCanonicalMapping.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
    }

    private func recordVerifiedFile(_ file: FileData, path: String) throws {
        let total = reading.bytes.addingReportingOverflow(file.bytes)
        guard content[path] == nil, file.bytes >= 0, !total.overflow else { throw CloudConnection.failure("cloud_undo_changed") }
        content[path] = file.digest
        reading.bytes = total.partialValue
        reading.files += 1
    }

    static func persistReadingProgress(_ store: CommanderPrivateStore, bytes: Int64, files: Int) throws {
        try store.write(JSONEncoder().encode(ReadingReceipt(bytes: bytes, files: files)), name: readingReceiptName, maximum: 1024)
    }

    private static func readingReceipt(from store: CommanderPrivateStore) throws -> ReadingReceipt? {
        guard let data = try store.read(readingReceiptName, maximum: 1024) else { return nil }
        let value = try JSONDecoder().decode(ReadingReceipt.self, from: data)
        guard value.bytes >= 0, value.files > 0 else { throw CloudConnection.failure("cloud_undo_changed") }
        return value
    }

    private func publishReadingProgress() throws {
        // Traversal starts at the first entry on each retry. Keep the last
        // durable count while already-counted files are being reverified.
        guard reading.files >= (publishedReading?.files ?? 0), reading != publishedReading else { return }
        try Self.persistReadingProgress(directory, bytes: reading.bytes, files: reading.files)
        publishedReading = reading
    }

    static func persistedProgress(_ store: CommanderPrivateStore, entryCount: Int,
                                  finalizedFile: Bool) throws -> CloudTransferQueue.Progress? {
        guard let value = try readingReceipt(from: store) else { return nil }
        if finalizedFile {
            guard value.files == 1 else { throw CloudConnection.failure("cloud_undo_changed") }
            return .init(phase: .reading, bytes: value.bytes, total: value.bytes, files: 0, fileTotal: 1)
        }
        guard value.files < entryCount else { throw CloudConnection.failure("cloud_undo_changed") }
        return .init(phase: .reading, bytes: value.bytes, files: value.files)
    }

    func restoreFile(_ url: URL, path: String) async throws -> Int64? {
        try directory.validateRoot()
        let bytes = try receipts.read(receiptName(path), maximum: 128 * 1024)
        let exists = SafeFileOperations.exists(url)
        guard let bytes else {
            guard !exists else { throw CloudConnection.failure("cloud_undo_changed") }
            return nil
        }
        let receipt = try JSONDecoder().decode(Receipt.self, from: bytes)
        guard receipt.path == path, receipt.version == versions[path] else { throw CloudConnection.failure("cloud_undo_changed") }
        guard exists else { return nil }
        // The process could have stopped after moving the file into the
        // payload but before syncing it or publishing the aggregate count.
        let actual = try await Self.fileData(url, syncingVerified: receipt.file)
        try Self.syncDirectory(url.deletingLastPathComponent())
        try recordVerifiedFile(actual, path: path)
        try publishReadingProgress()
        return actual.bytes
    }

    func retainFile(_ source: URL, at url: URL, path: String) async throws -> Int64 {
        try directory.validateRoot()
        guard let version = versions[path], !SafeFileOperations.exists(url) else { throw CloudConnection.failure("cloud_undo_changed") }
        let file = try await Self.fileData(source)
        try Task.checkCancellation()
        // Prepare the proof before placing the bytes. A crash between the
        // two publications may re-fetch a missing file, never adopt unknown bytes.
        try receipts.write(JSONEncoder().encode(Receipt(path: path, version: version, file: file)),
            name: receiptName(path), maximum: 128 * 1024)
        try directory.validateRoot()
        try FileManager.default.moveItem(at: source, to: url)
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw CloudConnection.failure("cloud_undo_changed") }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1, info.st_size == file.bytes,
              fsync(descriptor) == 0 else { throw CloudConnection.failure("cloud_undo_changed") }
        try Self.syncDirectory(url.deletingLastPathComponent())
        try recordVerifiedFile(file, path: path)
        // Record only files whose individual proof and payload were published.
        // On cold launch this is a display hint; resume rechecks the bytes.
        try publishReadingProgress()
        return file.bytes
    }

    func verifiedPayload() async throws -> [String: String] {
        try directory.validateRoot()
        guard Set(content.keys) == Set(versions.keys),
              try await RemoteContent.snapshotAsync(payload) == content else { throw CloudConnection.failure("cloud_undo_changed") }
        return content
    }

    private static func syncDirectory(_ url: URL) throws {
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw CloudConnection.failure("cloud_undo_changed") }
        defer { close(descriptor) }
        guard fsync(descriptor) == 0 else { throw CloudConnection.failure("cloud_undo_changed") }
    }

    private nonisolated static func fileData(_ url: URL, syncingVerified expected: FileData? = nil) async throws -> FileData {
        let worker = Task.detached { () throws -> FileData in
            let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else { throw CloudConnection.failure("cloud_undo_changed") }
            defer { close(descriptor) }
            var original = stat()
            guard fstat(descriptor, &original) == 0, original.st_mode & S_IFMT == S_IFREG,
                  original.st_uid == geteuid(), original.st_nlink == 1, original.st_size >= 0 else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
            var digest = SHA256()
            var size: Int64 = 0
            while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty {
                try Task.checkCancellation()
                size += Int64(data.count)
                digest.update(data: data)
            }
            var actual = stat(), named = stat()
            guard fstat(descriptor, &actual) == 0, lstat(url.path, &named) == 0,
                  [actual, named].allSatisfy({ $0.st_dev == original.st_dev && $0.st_ino == original.st_ino &&
                      $0.st_size == size && $0.st_nlink == 1 &&
                      $0.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec &&
                      $0.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec &&
                      $0.st_ctimespec.tv_sec == original.st_ctimespec.tv_sec &&
                      $0.st_ctimespec.tv_nsec == original.st_ctimespec.tv_nsec }),
                  size == original.st_size else { throw CloudConnection.failure("cloud_undo_changed") }
            let result = FileData(bytes: size, digest: "sha256:" + Data(digest.finalize()).base64EncodedString())
            if let expected {
                guard result == expected else { throw CloudConnection.failure("cloud_undo_changed") }
                try Task.checkCancellation()
                guard fsync(descriptor) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
            return result
        }
        return try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
    }
}

@MainActor enum PendingCloudDownload {
    private static var moving = Set<UUID>()
    struct TargetAnchor: Codable, Equatable {
        let volume: String
        let nonce: String
        var mountRoot: String? = nil
    }
    struct Job: Codable, Equatable {
        let id: UUID
        let endpoint: String
        let account: String
        let itemID: String
        let itemPath: String?
        let name: String
        let directory: String
        let device: UInt64
        let inode: UInt64
        let version: [String: String]
        var content: [String: String]?
        var move: Bool?
        var targetAnchor: TargetAnchor? = nil
        var copyVersionFormat: Int? = nil
        var iCloudSource: CloudStorageRoot? = nil
        var iCloudTreeFingerprint: Data? = nil
        var selectionProviderID: String? = nil

        @MainActor func matchesSelection(_ item: OneDriveItem, path: String?) -> Bool {
            guard name.utf8.elementsEqual(item.name.utf8) else { return false }
            if let selectionProviderID {
                return item.providerID == selectionProviderID &&
                    itemPath.map { path?.utf8.elementsEqual($0.utf8) == true } == true
            }
            if let itemPath, let path {
                guard path.utf8.elementsEqual(itemPath.utf8) else { return false }
                // Older read-only jobs already bind their root revision to
                // the provider's object ID, even if the browser ID changed.
                if copyVersionFormat == 1, let providerID = item.providerID, !providerID.isEmpty,
                   let revision = item.eTag, let savedVersion = version[""],
                   (try? CommanderReadOnlySnapshot.entryVersion(item, revision: revision, providerID: providerID)) == savedVersion {
                    return true
                }
            }
            return itemID == item.id
        }

        func validateICloudSource() throws {
            guard let iCloudSource else {
                guard iCloudTreeFingerprint == nil else { throw CloudConnection.failure("cloud_undo_changed") }
                return
            }
            try iCloudSource.validate()
            guard iCloudSource.namespace.hasPrefix("icloud:"), iCloudSource.entryExists == true,
                  let directory = iCloudSource.entryIsDirectory, iCloudSource.entryRevision != nil,
                  account == endpoint + ":" + iCloudSource.configurationIdentity,
                  let itemPath, itemPath.hasPrefix("/"), CloudConnection.validRelative(String(itemPath.dropFirst())),
                  iCloudSource.components.last.map({ OneDriveConflictNames.key($0) == OneDriveConflictNames.key(name) }) == true,
                  move != true, copyVersionFormat == 1, version[""] != nil,
                  directory ? (iCloudTreeFingerprint?.count == 32 && iCloudSource.directoryProviderID == iCloudSource.entryProviderID) :
                    (iCloudTreeFingerprint == nil && version.count == 1) else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
        }
    }
    private static let manifestLimit = 32 * 1024 * 1024
    private static var active = Set<UUID>()
    nonisolated static var directory: URL {
        CommanderCloudJournalLocation.directory("CloudDownloads")
    }
    static func folder(_ job: Job, root: URL) -> URL { root.appendingPathComponent(job.id.uuidString, isDirectory: true) }
    static func pending(root: URL = directory) throws -> [Job] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).compactMap { url in
            guard UUID(uuidString: url.lastPathComponent) != nil else { return nil }
            let manifest = url.appendingPathComponent("job.json")
            guard FileManager.default.fileExists(atPath: manifest.path) else { return nil }
            let data = try Data(contentsOf: manifest)
            guard data.count <= manifestLimit else { throw CloudConnection.failure("cloud_undo_changed") }
            let job = try JSONDecoder().decode(Job.self, from: data)
            guard job.id.uuidString == url.lastPathComponent, OneDriveClient.validName(job.name),
                  job.directory.hasPrefix("/") else { throw CloudConnection.failure("cloud_undo_changed") }
            return job
        }
    }
    private nonisolated static func networkDestination(_ url: URL) -> Bool {
        var fs = statfs()
        guard statfs(url.path, &fs) == 0 else { return false }
        return withUnsafePointer(to: &fs.f_fstypename) { $0.withMemoryRebound(to: CChar.self, capacity: 16) { String(cString: $0) == "smbfs" } }
    }
    private nonisolated static func targetVolume(_ url: URL, descriptor: Int32? = nil, matching expected: String? = nil) throws -> String {
        var fs = statfs()
        let status = descriptor.map { fstatfs($0, &fs) } ?? statfs(url.path, &fs)
        guard status == 0 else { throw POSIXError(.ENOTCONN) }
        func verifyOpenDirectory() throws {
            guard let descriptor else { return }
            var opened = stat(), named = stat()
            guard fstat(descriptor, &opened) == 0, lstat(url.path, &named) == 0,
                  opened.st_dev == named.st_dev, opened.st_ino == named.st_ino else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
        }
        let filesystem = withUnsafePointer(to: &fs.f_fstypename) { $0.withMemoryRebound(to: CChar.self, capacity: 16) { String(cString: $0) } }
        if filesystem == "smbfs" {
            return withUnsafePointer(to: &fs.f_mntfromname) { $0.withMemoryRebound(to: CChar.self, capacity: 1024) { "smb:" + String(cString: $0) } }
        }
        let ntfs = CommanderFileProperties.isFSKitNTFS(fs)
        if ntfs || (filesystem == "nfs" && NASExclusiveCopy.isLoopbackNFS(url)) {
            guard let identity = try NASExclusiveCopy.volume(url, matching: expected),
                  (ntfs ? identity.hasPrefix("ntfs:") :
                    identity.hasPrefix("nfs-export:") || identity.hasPrefix("nfs-session:")) else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            try verifyOpenDirectory()
            return identity
        }
        guard let uuid = try url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString else { throw CloudConnection.failure("cloud_undo_changed") }
        if filesystem == "exfat" { try verifyOpenDirectory() }
        // Existing plans can carry the generic UUID prefix for an exFAT target.
        let prefix = filesystem == "exfat" && expected?.hasPrefix("volume:") != true ? "exfat:" : "volume:"
        return prefix + uuid
    }
    private nonisolated static func anchorName(_ job: Job) -> String { ".OpenCommander-CloudTarget-" + job.id.uuidString }
    private nonisolated static func anchorBytes(_ job: Job) throws -> Data {
        guard let anchor = job.targetAnchor, UUID(uuidString: anchor.nonce) != nil,
              anchor.volume.utf8.count <= 4096,
              ["smb:", "volume:", "nfs-export:", "nfs-session:", "ntfs:", "exfat:"].contains(where: anchor.volume.hasPrefix) else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        return Data((job.id.uuidString + ":" + anchor.nonce).utf8)
    }
    nonisolated static func checkTargetMount(_ job: Job, legacyRemovableRoot: String? = nil) throws {
        guard let root = job.targetAnchor?.mountRoot ?? legacyRemovableRoot else { return }
        guard root.hasPrefix("/"), root != "/", root.utf8.count <= 4096, !root.contains("\0"),
              root.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              job.directory == root || job.directory.hasPrefix(root + "/") else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        if NASExclusiveCopy.isMissingMount(root) {
            let localVolume = job.targetAnchor.map { anchor in
                anchor.volume.hasPrefix("ntfs:") || anchor.volume.hasPrefix("exfat:")
            } == true || legacyRemovableRoot != nil
            throw CloudConnection.failure(localVolume ? "transfer_volume_reconnect" : "transfer_nas_reconnect")
        }
    }
    /// Marker access stays relative to one directory descriptor. A changed
    /// st_dev/st_ino alone after SMB remount cannot prove or disprove ownership.
    private nonisolated static func withAnchor(_ job: Job, allowMissing: Bool = false, _ body: (Int32, Bool) throws -> Void) throws {
        let url = URL(fileURLWithPath: job.directory), expected = try anchorBytes(job)
        try checkTargetMount(job)
        let parent = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw CloudConnection.failure("cloud_undo_changed") }; defer { close(parent) }
        var directoryInfo = stat()
        guard fstat(parent, &directoryInfo) == 0, directoryInfo.st_mode & S_IFMT == S_IFDIR,
              try targetVolume(url, descriptor: parent, matching: job.targetAnchor?.volume) == job.targetAnchor?.volume else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let fd = openat(parent, anchorName(job), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0, errno == ENOENT, allowMissing { try body(parent, false); return }
        guard fd >= 0 else { throw CloudConnection.failure("cloud_undo_changed") }; defer { close(fd) }
        var info = stat(), named = stat()
        // FSKit NTFS synthesizes read bits even for an owner-only marker.
        // The NTFS serial, owner, exact nonce and no foreign write bits still
        // have to match. Other filesystems keep the owner-only mode check.
        let disallowedMode: mode_t = job.targetAnchor?.volume.hasPrefix("ntfs:") == true ? 0o022 : 0o077
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_nlink == 1, info.st_mode & disallowedMode == 0, info.st_dev == directoryInfo.st_dev,
              info.st_size == expected.count else { throw CloudConnection.failure("cloud_undo_changed") }
        var bytes = Data(count: expected.count)
        let count = bytes.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, 0) }
        guard count == expected.count, bytes == expected,
              fstatat(parent, anchorName(job), &named, AT_SYMLINK_NOFOLLOW) == 0,
              named.st_dev == info.st_dev, named.st_ino == info.st_ino else { throw CloudConnection.failure("cloud_undo_changed") }
        try body(parent, true)
    }
    private nonisolated static func createAnchor(_ job: Job) throws {
        let url = URL(fileURLWithPath: job.directory), bytes = try anchorBytes(job)
        let parent = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw CloudConnection.failure("cloud_undo_changed") }; defer { close(parent) }
        var info = stat()
        guard fstat(parent, &info) == 0, UInt32(bitPattern: info.st_dev) == UInt32(truncatingIfNeeded: job.device), UInt64(info.st_ino) == job.inode,
              try targetVolume(url, descriptor: parent, matching: job.targetAnchor?.volume) == job.targetAnchor?.volume else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let fd = openat(parent, anchorName(job), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CloudConnection.failure("cloud_undo_changed") }
        var acknowledged = false
        defer {
            if !acknowledged {
                var opened = stat(), named = stat()
                if fstat(fd, &opened) == 0, fstatat(parent, anchorName(job), &named, AT_SYMLINK_NOFOLLOW) == 0,
                   opened.st_dev == named.st_dev, opened.st_ino == named.st_ino {
                    _ = unlinkat(parent, anchorName(job), 0); _ = fsync(parent)
                }
            }
            close(fd)
        }
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw POSIXError(.EIO) }; offset += count
            }
        }
        guard fsync(fd) == 0, fsync(parent) == 0 else { throw POSIXError(.EIO) }
        _ = try destination(job)
        acknowledged = true
    }
    private nonisolated static func removeAnchor(_ job: Job) throws {
        guard job.targetAnchor != nil else { return }
        try withAnchor(job, allowMissing: true) { parent, exists in
            if exists {
                guard unlinkat(parent, anchorName(job), 0) == 0, fsync(parent) == 0 else { throw POSIXError(.EIO) }
            }
        }
    }
    nonisolated static func destination(_ job: Job, legacyVolume: () throws -> String? = { nil }) throws -> URL {
        let url = URL(fileURLWithPath: job.directory, isDirectory: true)
        if job.targetAnchor != nil {
            try withAnchor(job) { _, _ in }; return url
        }
        let identity = try directoryIdentity(url)
        guard identity.inode == job.inode else { throw CloudConnection.failure("cloud_undo_changed") }
        if identity.device != job.device {
            // A migrated publication can supply its independently saved volume proof.
            guard let volume = try legacyVolume() else { throw CloudConnection.failure("cloud_undo_changed") }
            guard try NASExclusiveCopy.volume(url, matching: volume) == volume else {
                throw DurableFileCopy.Failure.targetVolumeChanged
            }
            let current = try directoryIdentity(url)
            guard current == identity else { throw DurableFileCopy.Failure.targetVolumeChanged }
        }
        return url
    }
    private nonisolated static func directoryIdentity(_ url: URL) throws -> (device: UInt64, inode: UInt64) {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { throw CloudConnection.failure("cloud_undo_changed") }
        return (NSNumber(value: info.st_dev).uint64Value, UInt64(info.st_ino))
    }
    static func iCloudCopyClient(_ item: OneDriveItem, client: any CommanderOnlineClient, move: Bool) -> CloudFileClient? {
        guard !move, let cloud = client as? CloudFileClient, cloud.profile.kind == "iclouddrive", let id = item.providerID else { return nil }
        if item.isFolder {
            let parts = id.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, ICloudBackendPathProof.validID(String(parts[0]), directory: true),
                  ICloudBackendPathProof.validRevision(String(parts[1])) else { return nil }
        } else {
            guard item.size.map({ $0 >= 0 }) == true, ICloudBackendPathProof.validID(id, directory: false),
                  item.providerRevision.map(ICloudBackendPathProof.validRevision) == true else { return nil }
        }
        return cloud
    }
    private struct ICloudTreeSnapshot {
        let storage: CloudStorageRoot
        let version: [String: String]
        let fingerprint: Data
    }
    private static func iCloudTreeSnapshot(_ item: OneDriveItem, path: String?, account: String, client: CloudFileClient) async throws -> ICloudTreeSnapshot {
        guard item.isFolder, let path, path.hasPrefix("/"), path.count > 1 else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let bound = try await client.iCloudTreeProof(String(path.dropFirst()), expectedAccount: account)
        let tree = bound.tree
        guard let revision = tree.root.etag, item.providerID == tree.root.itemID + "#" + revision else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        var entries = Dictionary(uniqueKeysWithValues: tree.entries.map { ($0.path, $0) })
        let version = try await CommanderReadOnlySnapshot.capture(item, client: client) { current, relative in
            if relative.isEmpty {
                guard current.isFolder, current.providerID == item.providerID else { throw CloudConnection.failure("cloud_undo_changed") }
                return
            }
            guard let expected = entries.removeValue(forKey: relative), current.isFolder == expected.directory else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            if expected.directory {
                guard current.providerID == expected.itemID + "#" + expected.etag else { throw CloudConnection.failure("cloud_undo_changed") }
            } else {
                guard current.providerID == expected.itemID, current.providerRevision == expected.etag,
                      current.size.map({ $0 >= 0 }) == true else { throw CloudConnection.failure("cloud_undo_changed") }
            }
        }
        guard entries.isEmpty, try await client.accountIdentity() == account else { throw CloudConnection.failure("cloud_undo_changed") }
        let ordered = ICloudBackendTreeProof(version: tree.version, root: tree.root, entries: tree.entries.sorted { $0.path < $1.path })
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let fingerprint = Data(SHA256.hash(data: try encoder.encode(ordered)))
        let storage = try tree.root.storageRoot(configurationIdentity: bound.configurationIdentity, entry: true)
        return ICloudTreeSnapshot(storage: storage, version: version, fingerprint: fingerprint)
    }
    private static func iCloudProof(_ item: OneDriveItem, path: String?, account: String, client: CloudFileClient) async throws -> CloudStorageRoot {
        guard let path, path.hasPrefix("/"), path.count > 1 else { throw CloudConnection.failure("cloud_undo_changed") }
        let proof = try await client.storageEntry(String(path.dropFirst()), expectedAccount: account)
        guard proof.entryExists == true, proof.entryIsDirectory == false,
              proof.entryProviderID == item.providerID, proof.entryRevision == item.providerRevision else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        return proof
    }
    static func prepare(_ item: OneDriveItem, client: any CommanderOnlineClient, destination: URL,
                        move: Bool = false, root: URL = directory, usePersistentDestination: Bool = false,
                        afterTargetAnchor: (() throws -> Void)? = nil, readOnlyCopy: Bool = false,
                        targetBinding: FileDropDestination? = nil) async throws -> Job {
        guard !readOnlyCopy || !move else { throw CloudConnection.failure("cloud_undo_changed") }
        let (binding, identity) = try await Task.detached {
            guard let binding = targetBinding ?? FileDropDestination(destination),
                  binding.isCurrent, binding.matchesDirectory(destination) else {
                throw CommanderArchiveFailure.destinationChanged
            }
            let identity = try directoryIdentity(destination)
            guard binding.isCurrent, binding.matchesDirectory(destination) else { throw CommanderArchiveFailure.destinationChanged }
            return (binding, identity)
        }.value
        try Task.checkCancellation()
        let account = try await client.accountIdentity()
        let itemPath = try await client.durablePath(item.id)
        if let existing = try pending(root: root).first(where: { saved in
            saved.endpoint == client.clientID && saved.account == account &&
                saved.matchesSelection(item, path: itemPath) &&
                saved.directory == destination.path && (saved.move == true) == move &&
                saved.copyVersionFormat == (readOnlyCopy ? 1 : nil)
        }) {
            _ = try await Task.detached {
                let existingTarget = try self.destination(existing)
                guard binding.isCurrent, binding.matchesDirectory(existingTarget) else { throw CommanderArchiveFailure.destinationChanged }
            }.value
            try Task.checkCancellation()
            if existing.iCloudSource != nil { try await verifySource(item, for: existing, client: client) }
            return existing
        }
        guard OneDriveClient.validName(item.name) else { throw CloudConnection.failure("cloud_undo_changed") }
        try Task.checkCancellation()
        let iCloud = readOnlyCopy ? iCloudCopyClient(item, client: client, move: move) : nil
        let tree: ICloudTreeSnapshot?
        if item.isFolder, let iCloud { tree = try await iCloudTreeSnapshot(item, path: itemPath, account: account, client: iCloud) }
        else { tree = nil }
        let version: [String: String]
        if let tree { version = tree.version }
        else if readOnlyCopy { version = try await CommanderReadOnlySnapshot.capture(item, client: client) }
        else { version = try await client.remoteSnapshot(item) }
        var intent = Job(id: UUID(), endpoint: client.clientID, account: account, itemID: item.id,
            itemPath: itemPath, name: item.name, directory: destination.path,
            device: identity.device, inode: identity.inode, version: version, move: move)
        intent.copyVersionFormat = readOnlyCopy ? 1 : nil
        if try client.persistentPath(item.id) != nil,
           let providerID = item.providerID, !providerID.isEmpty, providerID.utf8.count <= 8192 {
            intent.selectionProviderID = providerID
        }
        if readOnlyCopy, let cloud = client as? CloudFileClient, cloud.profile.kind == "iclouddrive" {
            if let tree {
                intent.iCloudSource = tree.storage
                intent.iCloudTreeFingerprint = tree.fingerprint
            } else {
                guard iCloud != nil, let revision = item.eTag,
                      version[""] == (try CommanderReadOnlySnapshot.entryVersion(item, revision: revision, providerID: item.providerID)) else {
                    throw CloudConnection.failure("cloud_undo_changed")
                }
                intent.iCloudSource = try await iCloudProof(item, path: itemPath, account: account, client: cloud)
            }
            try intent.validateICloudSource()
        }
        let draft = intent
        try Task.checkCancellation()
        let job = try await Task.detached {
            guard binding.isCurrent, binding.matchesDirectory(destination) else { throw CommanderArchiveFailure.destinationChanged }
            guard usePersistentDestination || networkDestination(destination) else { return draft }
            var anchored = draft
            let localMounts = NASExclusiveCopy.localDriveMountRoots(at: destination)
            let mount = NASExclusiveCopy.smbMountRoot(at: destination) ?? NASExclusiveCopy.loopbackNFSMountRoot(at: destination) ??
                localMounts.ntfs ?? localMounts.exFAT
            anchored.targetAnchor = TargetAnchor(volume: try targetVolume(destination), nonce: UUID().uuidString, mountRoot: mount)
            guard binding.isCurrent, binding.matchesDirectory(destination) else { throw CommanderArchiveFailure.destinationChanged }
            try createAnchor(anchored)
            return anchored
        }.value
        let container = folder(job, root: root)
        var createdContainer = false
        do {
            try Task.checkCancellation()
            if job.targetAnchor != nil { try afterTargetAnchor?() }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let rootFD = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard rootFD >= 0 else { throw POSIXError(.EIO) }; defer { close(rootFD) }
            guard mkdir(container.path, 0o700) == 0 else { throw CloudConnection.failure("cloud_undo_changed") }
            createdContainer = true
            try CommanderPrivateStore(container).write(JSONEncoder().encode(job), name: "job.json", maximum: manifestLimit)
            guard fsync(rootFD) == 0 else { throw POSIXError(.EIO) }
        } catch {
            // Only this call's newly created marker/container are eligible.
            // Existing destination entries and pre-existing journals stay put.
            _ = try? await Task.detached { try removeAnchor(job) }.value
            if createdContainer { try? FileManager.default.removeItem(at: container) }
            throw error
        }
#if DEBUG && targetEnvironment(macCatalyst)
        if CommanderRuntimeHooks.isMacUITestHost,
           let root = AppDelegate.macUITestRoot {
            let pause = root.appendingPathComponent("PauseCloudDownloadAfterCheckpoint")
            if FileManager.default.fileExists(atPath: pause.path) {
                try Data(job.id.uuidString.utf8).write(to: root.appendingPathComponent("CloudDownloadCheckpointReady.txt"), options: .atomic)
                while FileManager.default.fileExists(atPath: pause.path) { try await Task.sleep(nanoseconds: 250_000_000) }
            }
        }
#endif
        return job
    }
    static func verifySource(_ item: OneDriveItem, for job: Job, client: any CommanderOnlineClient) async throws {
        guard item.name == job.name,
              job.selectionProviderID.map({ item.providerID == $0 }) != false else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let version: [String: String]
        if let format = job.copyVersionFormat {
            guard format == 1, job.move != true else { throw CloudConnection.failure("cloud_undo_changed") }
            if let expected = job.iCloudSource {
                try job.validateICloudSource()
                guard let cloud = iCloudCopyClient(item, client: client, move: false), expected.entryIsDirectory == item.isFolder else {
                    throw CloudConnection.failure("cloud_undo_changed")
                }
                if item.isFolder {
                    let tree = try await iCloudTreeSnapshot(item, path: job.itemPath, account: job.account, client: cloud)
                    guard tree.fingerprint == job.iCloudTreeFingerprint, tree.storage == expected else {
                        throw CloudConnection.failure("cloud_undo_changed")
                    }
                    version = tree.version
                } else {
                    version = try await CommanderReadOnlySnapshot.capture(item, client: client)
                    guard try await iCloudProof(item, path: job.itemPath, account: job.account, client: cloud) == expected else {
                        throw CloudConnection.failure("cloud_undo_changed")
                    }
                }
            } else if (client as? CloudFileClient)?.profile.kind == "iclouddrive" {
                throw CloudConnection.failure("cloud_undo_changed")
            } else {
                let matchingNativeCopy = client is OneDriveClient && item.isFolder ? job.version : nil
                version = try await CommanderReadOnlySnapshot.capture(item, client: client, matchingNativeCopy: matchingNativeCopy)
            }
        } else { version = try await client.remoteSnapshot(item) }
        guard version == job.version else { throw CloudConnection.failure("cloud_undo_changed") }
    }
    private static func savedJob(_ job: Job, store: CommanderPrivateStore) throws -> Job {
        // Earlier releases placed mode-0644 metadata in a mode-0700 job
        // directory. Accept it here and use mode 0600 on the next write.
        guard let manifest = try store.read("job.json", maximum: manifestLimit, allowingLegacyReadPermissions: true) else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let saved = try JSONDecoder().decode(Job.self, from: manifest)
        var admitted = saved
        admitted.content = job.content
        guard admitted == job, job.content == nil || job.content == saved.content else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        return saved
    }
    static func recoverReadingProgress(_ job: Job, root: URL) throws -> CloudTransferQueue.Progress? {
        let container = folder(job, root: root)
        guard SafeFileOperations.exists(container) else { return nil }
        let store = try CommanderPrivateStore(container)
        let saved = try savedJob(job, store: store)
        let finalizedFile = saved.content?.count == 1 && saved.content?[""]?.hasPrefix("sha256:") == true
        if let progress = try CloudFolderDownloadCheckpoint.persistedProgress(store, entryCount: saved.version.count, finalizedFile: finalizedFile) {
            return progress
        }
        return .init(phase: .reading, files: 0)
    }
    static func resume(_ job: Job, client: any CommanderOnlineClient, root: URL = directory,
                       treeProgress: ((Int64, Int) -> Void)? = nil,
                       fileProgress: ((Int64, Int64?) -> Void)? = nil) async throws -> URL {
        guard active.insert(job.id).inserted else { throw CloudConnection.failure("cloud_undo_changed") }
        defer { active.remove(job.id) }
        _ = try destination(job)
        let container = folder(job, root: root), payload = container.appendingPathComponent("payload")
        guard SafeFileOperations.exists(container) else { throw CloudConnection.failure("cloud_undo_changed") }
        let store = try CommanderPrivateStore(container)
        let saved = try savedJob(job, store: store)
        guard client.clientID == job.endpoint, try await client.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_account") }
        let item = try await client.restoreReference(job.itemID, path: job.itemPath)
        try await verifySource(item, for: job, client: client)
        if let content = saved.content {
            guard try await RemoteContent.snapshotAsync(payload) == content else { throw CloudConnection.failure("cloud_undo_changed") }
            return payload
        }
        func verifyRevision() async throws {
            guard try await client.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_changed") }
            try await verifySource(item, for: job, client: client)
        }
        var ready = job
        let provedICloudFolder = job.iCloudTreeFingerprint != nil ? client as? CloudFileClient : nil
        if job.copyVersionFormat == 1, item.isFolder, let cloud = CommanderProviderSourceIdentity.supported(client) ?? provedICloudFolder {
            let checkpoint = try CloudFolderDownloadCheckpoint(container: container, store: store, versions: job.version)
            _ = try await cloud.downloadTree(item, matching: job.version, progress: treeProgress, checkpoint: checkpoint)
            try await verifyRevision()
            ready.content = try await checkpoint.verifiedPayload()
        } else if job.move != true, item.isFolder, let native = client as? OneDriveClient {
            // Older OneDrive copies stored object IDs and eTags without paths.
            // Derive the paths only from entries that match that original proof.
            let versions: [String: String]
            if job.copyVersionFormat == 1 { versions = job.version }
            else { versions = try await CommanderReadOnlySnapshot.capture(item, client: native, matchingNativeVersions: job.version) }
            let checkpoint = try CloudFolderDownloadCheckpoint(container: container, store: store, versions: versions,
                                                               matchingNativeCopy: job.copyVersionFormat == 1)
            _ = try await native.downloadTree(item, checkpoint: checkpoint, progress: treeProgress)
            try await verifyRevision()
            ready.content = try await checkpoint.verifiedPayload()
        } else {
            // This format has no per-file proof for private uncommitted bytes.
            if FileManager.default.fileExists(atPath: payload.path) { try FileManager.default.removeItem(at: payload) }
            let downloaded: URL
            if !item.isFolder, let native = client as? OneDriveClient, let fileProgress {
                downloaded = try await native.download(item, fileProgress: fileProgress)
            } else { downloaded = try await client.downloadTree(item) }
            defer { try? FileManager.default.removeItem(at: downloaded.deletingLastPathComponent()) }
            try await verifyRevision()
            try await FileOperationCancellation.copyAsync(downloaded, payload)
            ready.content = try await RemoteContent.snapshotAsync(payload)
        }
        try store.write(JSONEncoder().encode(ready), name: "job.json", maximum: manifestLimit, allowingLegacyReadPermissions: true)
        if !item.isFolder {
            var info = stat()
            guard lstat(payload.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == geteuid(), info.st_nlink == 1, info.st_size >= 0 else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            try CloudFolderDownloadCheckpoint.persistReadingProgress(store, bytes: info.st_size, files: 1)
        }
        return payload
    }
    static func hasMovePublication(_ job: Job, root: URL = directory) -> Bool {
        FileManager.default.fileExists(atPath: folder(job, root: root).appendingPathComponent("publication.json").path)
    }
    static func completeMove(_ job: Job, client: any CommanderOnlineClient, record: FileUndoRecord? = nil,
                             sourceLocation: String, root: URL = directory,
                             legacyVolume: () throws -> String? = { nil },
                             validateAuthority: () async throws -> Void = {}) async throws -> CloudUndoPayload {
        guard moving.insert(job.id).inserted else { throw CloudConnection.failure("cloud_undo_changed") }
        defer { moving.remove(job.id) }
        guard job.copyVersionFormat == nil, job.move == true, client.clientID == job.endpoint,
              try await client.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_account") }
        let destination = try destination(job, legacyVolume: legacyVolume)
        let publication = folder(job, root: root).appendingPathComponent("publication.json")
        if let record {
            guard record.destination.deletingLastPathComponent().standardizedFileURL == destination.standardizedFileURL,
                  record.replacedBackup == nil || record.hasVerifiedRecoveryProof else { throw CloudConnection.failure("cloud_undo_changed") }
            try record.verifyUnchangedDestination()
            try record.verifyRecovery()
            try JSONEncoder().encode(record).write(to: publication, options: .atomic)
        }
        let saved = try JSONDecoder().decode(FileUndoRecord.self, from: Data(contentsOf: publication))
        guard saved.destination.deletingLastPathComponent().standardizedFileURL == destination.standardizedFileURL,
              saved.replacedBackup == nil || saved.hasVerifiedRecoveryProof else { throw CloudConnection.failure("cloud_undo_changed") }
        try saved.verifyUnchangedDestination()
        try saved.verifyRecovery()
        let moveRoot = folder(job, root: root).appendingPathComponent("move")
        let existing = try PendingOnlineMove.pending(root: moveRoot)
        guard existing.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
        if let retained = existing.first {
            // Path-backed providers issue session-local IDs after relaunch.
            // Bind to the saved path when available; Graph uses stable IDs.
            let sameSource: Bool
            if let path = job.itemPath { sameSource = retained.source.path == path }
            else { sameSource = retained.source.id == job.itemID }
            guard retained.endpoint == job.endpoint, retained.account == job.account,
                  sameSource, retained.source.name == job.name,
                  retained.destinationLocation == saved.destination.path else { throw CloudConnection.failure("cloud_undo_changed") }
            return try await PendingOnlineMove.resume(retained, client: client, validateAuthority: validateAuthority)
        }
        let item = try await client.restoreReference(job.itemID, path: job.itemPath)
        try await verifySource(item, for: job, client: client)
        let content = try await RemoteContent.snapshotAsync(saved.destination)
        let retained = try await PendingOnlineMove.prepare(client, item: item, content: content, local: saved,
            sourceLocation: sourceLocation, destinationLocation: saved.destination.path, root: moveRoot)
        return try await PendingOnlineMove.resume(retained, client: client, validateAuthority: validateAuthority)
    }
    static func finish(_ job: Job, root: URL = directory) throws {
        try removeAnchor(job)
        if FileManager.default.fileExists(atPath: folder(job, root: root).path) {
            try FileManager.default.removeItem(at: folder(job, root: root))
        }
    }
}
#endif
