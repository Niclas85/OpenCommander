#if os(macOS) || targetEnvironment(macCatalyst)
import Foundation
import CryptoKit
import Darwin

/// Non-atomic, fail-closed publication for filesystems without exclusive rename.
/// New targets are visible while incomplete. Every target is created exclusively
/// and tagged before writing; pre-existing targets are never adopted or truncated.
/// Explicit replacement retains the old target in a private recovery directory.
enum NASExclusiveCopy {
    static func isConnectionFailure(_ error: Error) -> Bool {
        let value = error as NSError
        if FilesystemConnectionFailure.matches(domain: value.domain, code: value.code) { return true }
        return (value.userInfo[NSUnderlyingErrorKey] as? NSError).map { isConnectionFailure($0) } ?? false
    }
    /// A vanished Finder mount can turn an interrupted operation into ENOENT,
    /// or mask the original I/O error as an integrity failure. Probe only the
    /// mount's top-level name. Missing descendants on a mounted volume still
    /// require the normal journal and integrity checks.
    static func isMissingMountedVolume(_ path: String) -> Bool {
        let components = URL(fileURLWithPath: path).pathComponents
        guard components.count >= 4, components[0] == "/", components[1] == "Volumes" else { return false }
        var info = stat()
        return lstat("/Volumes/" + components[2], &info) != 0 && errno == ENOENT
    }
    static func ntfsMountRoot(at directory: URL) -> String? {
        localDriveMountRoots(at: directory).ntfs
    }
    static func localDriveMountRoots(at directory: URL) -> (ntfs: String?, exFAT: String?, apfsOrHFS: String?) {
        var info = statfs()
        guard statfs(directory.path, &info) == 0 else { return (nil, nil, nil) }
        switch filesystemType(info) {
        case "ntfs", "openntfs", "openntfs2": return (mountRoot(info), nil, nil)
        case "exfat": return (nil, mountRoot(info), nil)
        case "apfs", "hfs":
            let root = mountRoot(info)
            guard root.hasPrefix("/"), root != "/", !root.hasPrefix("/System/Volumes/") else { return (nil, nil, nil) }
            return (nil, nil, root)
        default: return (nil, nil, nil)
        }
    }
    static func smbMountRoot(at directory: URL) -> String? {
        var info = statfs()
        guard statfs(directory.path, &info) == 0, filesystemType(info) == "smbfs" else { return nil }
        return mountRoot(info)
    }
    static func loopbackNFSMountRoot(at directory: URL) -> String? {
        var info = statfs()
        guard statfs(directory.path, &info) == 0, isLoopbackNFS(info) else { return nil }
        return mountRoot(info)
    }
    static func isMissingMount(_ root: String) -> Bool {
        cachedMountRoots()?.contains(root) == false
    }
    static func cachedMountRoots() -> Set<String>? {
        // Consult mount registrations without asking an unresponsive server
        // for filesystem statistics. This is a presence check only.
        var mounts: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&mounts, MNT_NOWAIT)
        guard let mounts else { return nil }
        defer { free(mounts) }
        guard count > 0 else { return nil }
        return Set(UnsafeBufferPointer(start: mounts, count: Int(count)).map(mountRoot))
    }
    private static func mountRoot(_ info: statfs) -> String {
        withUnsafeBytes(of: info.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
    private static func ioFailure(_ fallback: Failure) -> Error {
        let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        return isConnectionFailure(error) ? error : fallback
    }
    static func writeMetadata(_ operation: () -> Int32) throws {
        while operation() != 0 {
            let code = errno
            if code == EINTR { continue }
            if code == ENOTSUP || code == EOPNOTSUPP || code == ENOSYS { throw Failure.unsupported }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }
    static func writeAll(_ fd: Int32, bytes: UnsafeRawBufferPointer, offset: off_t) throws {
        precondition(offset >= 0 && offset <= off_t.max - off_t(bytes.count))
        var written = 0
        while written < bytes.count {
            let count = pwrite(fd, bytes.baseAddress!.advanced(by: written), bytes.count - written, offset + off_t(written))
            if count < 0 {
                let savedError = errno
                if savedError == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: savedError) ?? .EIO)
            }
            guard count > 0 else { throw POSIXError(.EIO) }
            written += count
        }
    }
    static func synchronize(_ fd: Int32, refreshingReadCache: Bool = false,
                            perform: (Int32) -> Int32 = Darwin.fsync) throws {
        var transientRetries = 0
        while perform(fd) != 0 {
            let savedError = errno
            if savedError == EINTR { continue }
            if savedError == EAGAIN, transientRetries < 4 {
                var volume = statfs()
                if fstatfs(fd, &volume) == 0, filesystemType(volume) == "smbfs" {
                    // The SMB client can defer a flush under load. Retry the
                    // same descriptor before advancing its durable checkpoint.
                    transientRetries += 1
                    Thread.sleep(forTimeInterval: 0.025 * Double(transientRetries))
                    continue
                }
            }
            // A read-only SMB metadata probe uses this flush to refresh the
            // server's cached attributes. No writes depend on that flush.
            if refreshingReadCache && (savedError == ENOTSUP || savedError == EOPNOTSUPP || savedError == ENOSYS) { return }
            throw POSIXError(POSIXErrorCode(rawValue: savedError) ?? .EIO)
        }
    }
    // Keep syscall failures distinct from evidence that bytes changed. Capture
    // errno before reading the other descriptor, which could replace it.
    static func readExactBlock(_ fd: Int32, into buffer: inout [UInt8], count: Int, offset: off_t, shortRead: Failure) throws {
        precondition(count >= 0 && count <= buffer.count && offset >= 0)
        var done = 0
        while done < count {
            let amount = buffer.withUnsafeMutableBytes {
                pread(fd, $0.baseAddress!.advanced(by: done), count - done, offset + off_t(done))
            }
            if amount < 0 {
                let savedError = errno
                if savedError == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: savedError) ?? .EIO)
            }
            guard amount > 0 else { throw shortRead }
            done += amount
        }
    }
    static func verifyExistingBlock(source: Int32, target: Int32, sourceBuffer: inout [UInt8], targetBuffer: inout [UInt8], count: Int, offset: off_t) throws {
        try readExactBlock(source, into: &sourceBuffer, count: count, offset: offset, shortRead: .changedSource)
        try readExactBlock(target, into: &targetBuffer, count: count, offset: offset, shortRead: .changedTarget)
        try verifyReadback(sourceBuffer, targetBuffer, count: count)
    }
    private static func verifyReadback(_ source: [UInt8], _ target: [UInt8], count: Int) throws {
        precondition(count >= 0 && count <= source.count && count <= target.count)
        guard count > 0 else { return }
        // Compare only the bytes read for this block, including a short final block.
        let matches = source.withUnsafeBytes { left in
            target.withUnsafeBytes { right in
                memcmp(left.baseAddress!, right.baseAddress!, count) == 0
            }
        }
        guard matches else { throw Failure.changedTarget }
    }
    static func isSMB(_ url: URL) -> Bool {
        smbMountRoot(at: url) != nil
    }
    static func isWebDAV(_ url: URL) -> Bool {
        filesystemType(url) == "webdav"
    }
    static func isLoopbackNFS(_ url: URL) -> Bool {
        var info = statfs()
        return statfs(url.path, &info) == 0 && isLoopbackNFS(info)
    }
    static func usesLoopbackNFSTransfer(from sourceParent: URL, to targetParent: URL, move: Bool) -> Bool {
        if isLoopbackNFS(targetParent) { return !move || filesystemType(sourceParent) == "apfs" }
        return isLoopbackNFS(sourceParent) && filesystemType(targetParent) == "apfs"
    }
    static func usesPrivateLoopbackNFSJournal(from sourceParent: URL, to targetParent: URL, move: Bool) -> Bool {
        isLoopbackNFS(targetParent) && (!move || filesystemType(sourceParent) == "apfs")
    }
    private static func isLoopbackNFS(_ info: statfs) -> Bool {
        var info = info
        guard filesystemType(info) == "nfs" else { return false }
        let source = withUnsafeBytes(of: &info.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return ["localhost:/", "127.0.0.1:/", "[::1]:/"].contains { source.hasPrefix($0) }
    }
    static func isExFAT(_ url: URL) -> Bool {
        filesystemType(url) == "exfat"
    }

    static func isFSKitNTFS(_ url: URL) -> Bool {
        isOpenCommanderNTFS(filesystemType(url))
    }
    // macOS needs two of exFAT's 255 UTF-16 units for the AppleDouble prefix.
    static let exFATMetadataNameLimit = 253

    static func usesPrivateExFATJournal(from sourceParent: URL, to targetParent: URL, move: Bool,
                                       replace: Bool = false) -> Bool {
        let sourceType = filesystemType(sourceParent), targetType = filesystemType(targetParent)
        let sourceSupportsRetention = sourceType == "apfs" || sourceType == "smbfs" || isOpenCommanderNTFS(sourceType)
        let targetSupportsPublication = targetType == "apfs" || targetType == "exfat" ||
            targetType == "smbfs" || isOpenCommanderNTFS(targetType)
        // A shared SMB directory may report 0777 even for mkdir(0700).
        // Keep recovery proofs on private APFS for fresh Mac-to-SMB copies.
        if sourceType == "apfs" && targetType == "smbfs" && !move && !replace { return true }
        // FAT32 has neither hard links nor RENAME_EXCL. Claim fresh
        // names with O_EXCL and keep the recovery journal on local APFS.
        if targetType == "msdos" { return !move && !replace && sourceType == "apfs" }
        if replace && targetType != "exfat" {
            return sourceType == "exfat" && (targetType == "apfs" || targetType == "smbfs")
        }
        // Copies from exFAT also need the engine that restores portable mode
        // bits and exact timestamps on the destination.
        return (targetType == "exfat" && (!move || sourceSupportsRetention)) ||
            (sourceType == "exfat" && targetSupportsPublication)
    }
    private static func isOpenCommanderNTFS(_ type: String?) -> Bool {
        type == "openntfs" || type == "openntfs2"
    }
    private static func supportsExclusiveLinkCopy(to folder: URL) -> Bool {
        let type = filesystemType(folder)
        return type == "apfs" || type == "ext4" || isOpenCommanderNTFS(type)
    }
    private static func filesystemType(_ url: URL) -> String? {
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { return nil }
        return filesystemType(info)
    }
    private static func filesystemType(_ info: statfs) -> String {
        withUnsafeBytes(of: info.f_fstypename) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
    static func summary(_ stage: URL, matching endpoints: (source: URL, target: URL, moving: Bool)? = nil)
        throws -> (bytes: Int64, total: Int64, backup: URL?, quarantine: URL?,
                   cancelledPayloadDiscarded: Bool, cancelledRecovery: URL?, committedPublication: Bool, files: Int) {
        let value = try readJournal(stage)
        if let endpoints {
            guard value.source == endpoints.source.path, value.target == endpoints.target.path,
                  (value.move == true) == endpoints.moving else { throw Failure.invalidJournal }
        }
        let discarded = value.state == .cancelled && value.cancelCleanupDone == true
        let retained = discarded && value.privateExFATJournalParent != nil &&
            (value.backupReady == true || value.entries.contains { $0.cancelRetired == true })
        return (discarded ? 0 : value.entries.reduce(0) { $0 + $1.offset }, value.entries.reduce(0) { $0 + $1.size },
                value.backupReady == true ? replacementBackup(value, stage: stage) : nil,
                value.state == .completed && value.move == true ? quarantine(value) : nil,
                discarded, retained ? cancellationRecovery(value) : nil,
                value.version == 2 && value.state == .completed,
                value.entries.lazy.filter { !$0.directory }.count)
    }
    enum Failure: Int, CustomNSError, LocalizedError {
        // Explicit wire codes survive app/module names and language changes.
        case unsafePath = 0, conflict = 1, changedSource = 2, changedTarget = 3, invalidJournal = 4, unsupported = 5
        case exFATNameTooLong = 6, targetOwnershipLost = 7
        case previousReplacementMetadataChanged = 8, replacementClaimRemovalUnsupported = 9
        case smbReplacementRefused = 10
        case nfsOwnershipClaimRefused = 11
        static var errorDomain: String { "OpenCommander.NASExclusiveCopy" }
        var errorCode: Int { rawValue }
        var errorDescription: String? {
            let key: String
            switch self {
            case .conflict: key = "history_error_exists"
            case .unsupported: key = "transfer_metadata_unsupported"
            case .exFATNameTooLong: key = "transfer_exfat_name_too_long"
            case .targetOwnershipLost: key = "transfer_target_ownership_lost"
            case .previousReplacementMetadataChanged: key = "transfer_cancel_previous_metadata"
            case .replacementClaimRemovalUnsupported: key = "transfer_cancel_smb_claim"
            case .smbReplacementRefused: key = "transfer_smb_replace_refused"
            case .nfsOwnershipClaimRefused: key = "transfer_nfs_ownership_claim_refused"
            default: key = "transfer_integrity_changed"
            }
            return L10n.get(key)
        }
        var errorUserInfo: [String: Any] { [NSLocalizedDescriptionKey: errorDescription!] }
    }

    static func ownershipClaimError(_ code: Int32, loopbackNFS: Bool) -> Error {
        let error = POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        if isConnectionFailure(error) { return error }
        if loopbackNFS, [.EPERM, .ENOTSUP, .ENOSYS].contains(error.code) {
            return Failure.nfsOwnershipClaimRefused
        }
        return Failure.unsupported
    }
    enum Control { case proceed, pause, cancel }
    struct NeedsLocalTreeCopy: Error {
        let volumes: PlanningVolumes
    }
    private struct ControlInterruption: Error { let command: Control }
    // Injected only by acceptance tests; production callers keep the no-op.
    enum Checkpoint {
        case taggedUncheckpointedFile
        case createdUnclaimedPrivateFile, beforePreparedPublication, publishedPreparedFile
        case wroteUncheckpointedBytes, retainedPrevious, retainedSource, verifiedExistingBytes
        case readSourceBlock, readDestinationBlock, willRetainSource, cancelRetiredOutput, cancelRestoredPrevious
        case writingTargetDates
        case flushingTargetPayload
    }
    enum State: String, Codable { case ready, backingUp, copying, paused, cancelled, moving, completed }
    struct Entry: Codable {
        let path: String
        let directory: Bool
        let size: Int64
        var digest: Data?
        var owned = false
        var offset: Int64 = 0
        var complete = false
        var metadata: Metadata?
        var metadataApplied: Bool?
        var observedTargetDates: TargetDates?
        var targetProvenance: Data?
        var targetMACL: Data?

        // macOS adds these to newly created APFS objects. Pin the observed
        // values for verification only. Never write or remove the Mac's access label.
        mutating func recordLocalLabels(_ attributes: [String: Data]) {
            guard owned, complete, metadataApplied != true, let metadata else { return }
            if metadata.attributes[provenanceAttribute] == nil, let value = attributes[provenanceAttribute],
               (1...64).contains(value.count) { targetProvenance = value }
            if metadata.attributes[maclAttribute] == nil, let value = attributes[maclAttribute],
               (1...1024).contains(value.count) { targetMACL = value }
        }
        var ownedInode: UInt64?
        var cancelRetired: Bool?
        var symbolicLink: Data?
        var linkCompanionDigest: Data?
        // Uncheckpointed private prefix. Resume still compares every byte.
        var preparedBytes: Int64?
        var originalPath: String?
        var sourcePath: String { originalPath ?? path }

        var kind: mode_t { directory ? S_IFDIR : symbolicLink != nil ? S_IFLNK : S_IFREG }
        var noFollowOpenFlag: Int32 { symbolicLink != nil ? O_SYMLINK : O_NOFOLLOW }

        var canRepairUnwrittenDigest: Bool {
            !directory && symbolicLink == nil && digest?.count == 32 && !owned && ownedInode == nil && offset == 0 &&
                !complete && metadataApplied != true && observedTargetDates == nil && cancelRetired != true
        }

        var targetMetadata: Metadata? {
            guard var metadata else { return nil }
            observedTargetDates?.apply(to: &metadata)
            if let targetMACL { metadata.attributes[maclAttribute] = targetMACL }
            if let targetProvenance { metadata.attributes[provenanceAttribute] = targetProvenance }
            return metadata
        }
    }
    struct Metadata: Codable, Equatable {
        var attributes: [String: Data]
        var modified: Int
        var modifiedNanos: Int
        var created: Int
        var createdNanos: Int
        var mode: UInt16
        var flags: UInt32
        var acl: String?
        var network: Bool
        var portableMode: Bool?
    }
    struct TargetDates: Codable, Equatable {
        let modified: Int, modifiedNanos: Int
        let created: Int, createdNanos: Int

        init(_ metadata: Metadata) {
            modified = metadata.modified; modifiedNanos = metadata.modifiedNanos
            created = metadata.created; createdNanos = metadata.createdNanos
        }
        func apply(to metadata: inout Metadata) {
            metadata.modified = modified; metadata.modifiedNanos = modifiedNanos
            metadata.created = created; metadata.createdNanos = createdNanos
        }
        func matchesNFSFallback(before: TargetDates, requested: TargetDates) -> Bool {
            guard created == 0, createdNanos == 0 else { return false }
            // An export may acknowledge SETATTR and retain its exact timestamp.
            // The caller reopens the entry to confirm the observed metadata.
            if self == before { return true }
            // Cloud-backed NFS exports can report only whole seconds or
            // milliseconds and may have no native creation date.
            return modified == requested.modified &&
                (modifiedNanos == 0 || modifiedNanos == requested.modifiedNanos / 1_000_000 * 1_000_000)
        }
        var isValid: Bool { (0..<1_000_000_000).contains(modifiedNanos) && (0..<1_000_000_000).contains(createdNanos) }
    }
    private struct PortableTimestamps: Codable {
        let modified: Int, modifiedNanos: Int
        let created: Int, createdNanos: Int
        var wholeSecondModification: Bool? = nil
        var observedCreation: Int? = nil
        var smbCreationNanos: Int? = nil

        var hasFraction: Bool { modifiedNanos != 0 || createdNanos != 0 }
        // Some SMB servers report mtime as birth time when the backing
        // filesystem has no independent birth time. Bind the saved pair to
        // the refreshed pathname after close, at SMB FILETIME precision.
        func restoresSMB(_ info: stat) -> Bool {
            let m = info.st_mtimespec, c = info.st_birthtimespec
            guard (0..<1_000_000_000).contains(modifiedNanos),
                  (0..<1_000_000_000).contains(createdNanos),
                  m.tv_sec == modified, m.tv_nsec == modifiedNanos / 100 * 100 else { return false }
            return (c.tv_sec == created && c.tv_nsec == createdNanos / 100 * 100) ||
                (c.tv_sec == m.tv_sec && c.tv_nsec == m.tv_nsec) ||
                (c.tv_sec == observedCreation && c.tv_nsec == smbCreationNanos)
        }
        func restores(_ info: stat, resolution: TimestampResolution) -> Bool {
            // An external change to either on-disk date invalidates the
            // saved precision. Use the new native dates for a subsequent copy.
            let creationFraction = info.st_birthtimespec.tv_nsec
            // FAT32 exposes both times rounded down to even seconds.
            // Trust the precision marker only while both disk dates match.
            if resolution.modified == 2_000_000_000 {
                return (0..<1_000_000_000).contains(modifiedNanos) &&
                    (0..<1_000_000_000).contains(createdNanos) &&
                    info.st_mtimespec.tv_sec == (modified & ~1) && info.st_mtimespec.tv_nsec == 0 &&
                    info.st_birthtimespec.tv_sec == (created & ~1) && creationFraction == 0
            }
            let modificationMatches = (0..<1_000_000_000).contains(modifiedNanos) &&
                modified == info.st_mtimespec.tv_sec &&
                info.st_mtimespec.tv_nsec == modifiedNanos / resolution.modified * resolution.modified
            guard modificationMatches, (0..<1_000_000_000).contains(createdNanos) else { return false }
            if resolution.immutableCreation {
                return observedCreation == info.st_birthtimespec.tv_sec && creationFraction == 0
            }
            let roundedCreation = createdNanos / resolution.created * resolution.created
            return hasFraction && created == info.st_birthtimespec.tv_sec &&
                (creationFraction == roundedCreation || (resolution.wholeSecondCreation && creationFraction == 0))
        }
        func restoresMissingBirthTime(_ info: stat) -> Bool {
            let nativeModifiedNanos = info.st_mtimespec.tv_nsec
            // Cloud-backed NFS can truncate mtime. Accept whole seconds only
            // for a marker written after observing that specific rounding.
            return info.st_birthtimespec.tv_sec == 0 && info.st_birthtimespec.tv_nsec == 0 &&
                (0..<1_000_000_000).contains(modifiedNanos) &&
                (0..<1_000_000_000).contains(createdNanos) &&
                info.st_mtimespec.tv_sec == modified &&
                (nativeModifiedNanos == modifiedNanos ||
                 nativeModifiedNanos == modifiedNanos / 1_000_000 * 1_000_000 ||
                 (wholeSecondModification == true && nativeModifiedNanos == 0))
        }
        func observesWholeSecondModification(_ info: stat) -> Bool {
            modifiedNanos >= 1_000_000 && info.st_mtimespec.tv_sec == modified && info.st_mtimespec.tv_nsec == 0 &&
                info.st_birthtimespec.tv_sec == 0 && info.st_birthtimespec.tv_nsec == 0
        }
        func write(to fd: Int32) throws {
            let data = try JSONEncoder().encode(self)
            try data.withUnsafeBytes { bytes in
                try NASExclusiveCopy.writeMetadata { fsetxattr(fd, timestampsMarker, bytes.baseAddress, bytes.count, 0, 0) }
            }
        }
    }
    private typealias TimestampResolution = (modified: Int, created: Int, wholeSecondCreation: Bool, immutableCreation: Bool)
    private static let timestampsMarker = "com.opencommander.precise-times-v1"
    private static let hiddenMarker = "com.opencommander.ntfs-hidden-v1"
    private static func usesNTFSFlags(_ fd: Int32) throws -> Bool {
        var fs = statfs()
        guard fstatfs(fd, &fs) == 0 else { throw ioFailure(.changedTarget) }
        return isOpenCommanderNTFS(filesystemType(fs))
    }
    private static let modeMarker = "com.opencommander.posix-mode-v1"
    private static func readSmallSMBAttribute(_ fd: Int32, name: String, buffer: inout [UInt8]) throws -> Data? {
        let read = buffer.withUnsafeMutableBytes { fgetxattr(fd, name, $0.baseAddress, $0.count, 0, 0) }
        if read < 0 {
            guard errno == ERANGE else { throw ioFailure(.unsupported) }
            return nil
        }
        guard read <= buffer.count else { throw Failure.changedSource }
        // A full buffer needs the exact-length check before it can be accepted.
        guard read < buffer.count else { return nil }
        return Data(buffer.prefix(read))
    }
    private static func metadataCapabilities(_ fd: Int32, network: Bool) throws -> (timestampResolution: TimestampResolution?, portableMode: Bool, portableBirthTime: Bool) {
        if network { return (nil, true, false) }
        var filesystem = statfs()
        guard fstatfs(fd, &filesystem) == 0 else { throw ioFailure(.unsupported) }
        if isLoopbackNFS(filesystem) { return (nil, true, true) }
        return withUnsafePointer(to: &filesystem.f_fstypename) {
            $0.withMemoryRebound(to: CChar.self, capacity: 16) {
                switch String(cString: $0) {
                case "hfs": return ((1_000_000_000, 1_000_000_000, false, false), false, false)
                // exFAT stores a 10 ms creation increment. After setting
                // it, the mounted driver can report whole seconds until reopen.
                case "msdos": return ((2_000_000_000, 2_000_000_000, true, false), true, false)
                case "exfat": return ((10_000_000, 10_000_000, true, false), true, false)
                // Ext4Kit reports seconds and leaves native birth time unchanged.
                case "ext4": return ((1_000_000_000, 1_000_000_000, true, true), false, false)
                case "openntfs", "openntfs2": return (nil, true, false)
                default: return (nil, false, false)
                }
            }
        }
    }
    private static func metadata(_ fd: Int32, network: Bool, verifiedModified: NFSModification? = nil,
                                 ordinaryCompanionName: Bool = false, smbDates: (PortableTimestamps) -> Void = { _ in }) throws -> (value: Metadata, exactTimestamps: Bool) {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw ioFailure(.changedSource) }
        let capabilities = try metadataCapabilities(fd, network: network)
        if let verifiedModified {
            guard capabilities.portableBirthTime else { throw Failure.changedTarget }
            info.st_mtimespec = verifiedModified.value
        }
        // A size probe is another SMB round trip for each leaf. Most name
        // lists fit here, including empty ones. Keep the bounded retry for
        // larger lists and require a complete snapshot before hashing values.
        var names = [CChar](repeating: 0, count: 1024)
        var listed = flistxattr(fd, &names, names.count, 0)
        if listed < 0, errno == EPERM, ordinaryCompanionName, info.st_mode & S_IFMT == S_IFREG {
            var volume = statfs()
            // The macOS metadata transport reserves this spelling on these
            // volumes and refuses an independent xattr namespace for it.
            // POSIX dates, mode and data still come from the opened file.
            if fstatfs(fd, &volume) == 0, NativeDirectoryContents.usesAppleDouble(volume) { listed = 0 }
        }
        if listed < 0 && errno == ERANGE {
            let length = flistxattr(fd, nil, 0, 0)
            guard length >= 0 else { throw ioFailure(.unsupported) }
            guard length <= 1024 * 1024 else { throw Failure.unsupported }
            names = [CChar](repeating: 0, count: length)
            listed = flistxattr(fd, &names, length, 0)
            guard listed >= 0 else { throw ioFailure(.changedSource) }
            guard listed == length else { throw Failure.changedSource }
        }
        guard listed >= 0 else { throw ioFailure(.unsupported) }
        guard listed <= names.count, listed == 0 || names[listed - 1] == 0 else { throw Failure.changedSource }
        var values: [String: Data] = [:]
        var consumed = 0
        var smallAttribute = [UInt8](repeating: 0, count: network ? 1024 : 0)
        for nameBytes in names.prefix(listed).split(separator: 0) {
            let name = String(decoding: nameBytes.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if name == marker || name == publicationClaim || name == "com.opencommander.replace-lock" { continue }
            // SMB can fetch ordinary short attributes without a separate
            // size request. Resource forks support partial reads, so keep
            // their explicit size probe even when the fork is small.
            if network, name != "com.apple.ResourceFork",
               let data = try readSmallSMBAttribute(fd, name: name, buffer: &smallAttribute) {
                if name == timestampsMarker, data.count > 256 { continue }
                guard consumed + data.count <= 32 * 1024 * 1024 else { throw Failure.unsupported }
                values[name] = data; consumed += data.count
                continue
            }
            let size = fgetxattr(fd, name, nil, 0, 0, 0)
            guard size >= 0 else { throw ioFailure(.unsupported) }
            if name == timestampsMarker, size > 256 { continue }
            guard size <= 16 * 1024 * 1024, consumed + size <= 32 * 1024 * 1024 else { throw Failure.unsupported }
            var data = Data(count: size)
            let read = data.withUnsafeMutableBytes { fgetxattr(fd, name, $0.baseAddress, $0.count, 0, 0) }
            guard read >= 0 else { throw ioFailure(.changedSource) }
            guard read == size else { throw Failure.changedSource }
            values[name] = data; consumed += size
        }
        var aclText: String?
        if let acl = acl_get_fd(fd) {
            defer { acl_free(UnsafeMutableRawPointer(acl)) }
            if let text = acl_to_text(acl, nil) {
                defer { acl_free(text) }
                let value = String(cString: text)
                if value.split(separator: "\n").count > 1 { aclText = value }
            } else { throw Failure.unsupported }
        } else if errno != ENOTSUP && errno != ENOENT { throw ioFailure(.unsupported) }
        if values[hiddenMarker] == Data([1]), try usesNTFSFlags(fd) {
            values.removeValue(forKey: hiddenMarker)
            info.st_flags |= UInt32(UF_HIDDEN)
        }
        let savedMode = values.removeValue(forKey: modeMarker)
        let savedTimestamps = values.removeValue(forKey: timestampsMarker)
        let exactDates = savedTimestamps.flatMap { try? JSONDecoder().decode(PortableTimestamps.self, from: $0) }.flatMap { dates -> PortableTimestamps? in
            if network { smbDates(dates); return nil }
            if capabilities.portableBirthTime { return dates.restoresMissingBirthTime(info) ? dates : nil }
            guard let resolution = capabilities.timestampResolution else { return nil }
            return dates.restores(info, resolution: resolution) ? dates : nil
        }
        var mode = info.st_mode & 0o777, portable = false
        if capabilities.portableMode, let savedMode {
            guard savedMode.count <= 4, let text = String(data: savedMode, encoding: .utf8),
                  let saved = UInt16(text, radix: 8), saved <= 0o777 else { throw Failure.unsupported }
            mode = saved; portable = true
        }
        let value = Metadata(attributes: values, modified: exactDates?.modified ?? info.st_mtimespec.tv_sec, modifiedNanos: exactDates?.modifiedNanos ?? info.st_mtimespec.tv_nsec,
                        created: exactDates?.created ?? info.st_birthtimespec.tv_sec, createdNanos: exactDates?.createdNanos ?? info.st_birthtimespec.tv_nsec,
                        mode: mode, flags: info.st_flags, acl: aclText, network: network, portableMode: portable)
        return (value, capabilities.timestampResolution != nil || capabilities.portableBirthTime)
    }
    private static func captureMetadata(_ url: URL, verifiedModified: NFSModification? = nil,
                                        symbolicLink: Bool = false, inspect: (Int32) throws -> Void = { _ in }) throws -> (value: Metadata, exactTimestamps: Bool) {
        var fd = open(url.path, O_RDONLY | (symbolicLink ? O_SYMLINK : O_NOFOLLOW) | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw ioFailure(.changedSource) }; defer { if fd >= 0 { close(fd) } }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw ioFailure(.changedSource) }
        let kind = info.st_mode & S_IFMT
        guard symbolicLink ? kind == S_IFLNK : (kind == S_IFREG || kind == S_IFDIR) else { throw Failure.changedSource }
        // Inspect the open object. statfs on a link's pathname follows its
        // target, which may be missing or live on another filesystem.
        var volume = statfs()
        guard fstatfs(fd, &volume) == 0 else { throw ioFailure(.changedSource) }
        let network = filesystemType(volume) == "smbfs"
        // Newly written SMB sources can still have lease-cached timestamps.
        // Flush the existing handle before accepting a metadata baseline; no
        // source bytes, permissions or timestamps are explicitly changed.
        if network { try synchronize(fd, refreshingReadCache: true) }
        try inspect(fd)
        var savedSMBDates: PortableTimestamps?
        let captured = try metadata(fd, network: network, verifiedModified: verifiedModified,
                                    ordinaryCompanionName: url.lastPathComponent.hasPrefix("._"),
                                    smbDates: { savedSMBDates = $0 })
        var value = captured.value
        if network {
            var opened = stat(), refreshed = stat()
            guard fstat(fd, &opened) == 0 else { throw ioFailure(.changedSource) }
            close(fd); fd = -1
            // Read the pathname after closing the SMB handle as well: its
            // attribute cache may differ from the handle's. Content
            // is independently hashed again before any source is relocated.
            guard lstat(url.path, &refreshed) == 0 else { throw ioFailure(.changedSource) }
            guard opened.st_dev == refreshed.st_dev,
                  opened.st_ino == refreshed.st_ino, opened.st_size == refreshed.st_size,
                  opened.st_mode & S_IFMT == refreshed.st_mode & S_IFMT else { throw Failure.changedSource }
            value.modified = refreshed.st_mtimespec.tv_sec; value.modifiedNanos = refreshed.st_mtimespec.tv_nsec
            value.created = refreshed.st_birthtimespec.tv_sec; value.createdNanos = refreshed.st_birthtimespec.tv_nsec
            if let savedSMBDates, savedSMBDates.restoresSMB(refreshed) {
                value.modifiedNanos = savedSMBDates.modifiedNanos
                value.created = savedSMBDates.created
                value.createdNanos = savedSMBDates.createdNanos
            }
            // SMB maps the DOS archive bit to a privileged BSD system flag.
            // It is not a portable permission and can change on every write.
            value.flags = refreshed.st_flags & ~UInt32(SF_ARCHIVED)
        }
        // SMB servers may synthesize the DOS hidden bit for every dotfile.
        // Its visibility is already preserved by the name; it is not a newly
        // added user flag or evidence of another writer changing the item.
        if value.network && url.lastPathComponent.hasPrefix(".") { value.flags &= ~UInt32(UF_HIDDEN) }
        return (value, captured.exactTimestamps)
    }
    private static func attributesMatch(_ actual: Metadata, _ expected: Metadata, exactTimestamps: Bool) -> Bool {
        // SMB modes are client-synthesized access masks, not portable POSIX ACLs.
        // NTFS and SMB timestamps have 100 ns resolution; allow rounding to 1 us.
        let modeMatches = expected.network && expected.portableMode != true ? true :
            actual.mode == expected.mode && (!actual.network || actual.portableMode == true)
        let tolerance = exactTimestamps ? 0.0 : 0.000001
        return actual.attributes == expected.attributes && actual.acl == expected.acl && actual.flags == expected.flags && modeMatches &&
            abs(Double(actual.modified) - Double(expected.modified) + (Double(actual.modifiedNanos) - Double(expected.modifiedNanos)) / 1e9) <= tolerance &&
            abs(Double(actual.created) - Double(expected.created) + (Double(actual.createdNanos) - Double(expected.createdNanos)) / 1e9) <= tolerance
    }
    @discardableResult
    private static func applyMetadata(_ expected: Metadata, to fd: Int32, network: Bool,
                                      allowUnsupportedDates: Bool = false,
                                      symbolicLink: Bool = false, beforeDates: () throws -> Void = {},
                                      flush: (Int32) throws -> Void = { try synchronize($0) }) throws -> Bool {
        let capabilities = try metadataCapabilities(fd, network: network)
        // FSKit returns zero BSD flags on this driver. Retain only the
        // hidden bit portably. Never suppress immutable or access flags.
        var nativeFlags = expected.flags
        if nativeFlags & UInt32(UF_HIDDEN) != 0, try usesNTFSFlags(fd) {
            guard expected.attributes[hiddenMarker] == nil else { throw Failure.unsupported }
            try Data([1]).withUnsafeBytes { bytes in
                try writeMetadata { fsetxattr(fd, hiddenMarker, bytes.baseAddress, bytes.count, 0, 0) }
            }
            nativeFlags &= ~UInt32(UF_HIDDEN)
        }
        for (name, value) in expected.attributes {
            try value.withUnsafeBytes { bytes in
                try writeMetadata { fsetxattr(fd, name, bytes.baseAddress, bytes.count, 0, 0) }
            }
        }
        if let text = expected.acl {
            guard let acl = acl_from_text(text) else { throw Failure.unsupported }
            defer { acl_free(UnsafeMutableRawPointer(acl)) }
            try writeMetadata { acl_set_fd(fd, acl) }
        }
        if !expected.network || expected.portableMode == true {
            if capabilities.portableMode {
                // Some network and removable volumes expose synthesized mode masks. Preserve the original
                // rwx bits as metadata for a faithful return to a POSIX volume;
                // this does not claim to change the server's access policy.
                let mode = Data(String(expected.mode, radix: 8).utf8)
                try mode.withUnsafeBytes { bytes in
                    try writeMetadata { fsetxattr(fd, modeMarker, bytes.baseAddress, bytes.count, 0, 0) }
                }
            } else if !symbolicLink { try writeMetadata { fchmod(fd, expected.mode) } }
        }
        // HFS+ and exFAT round timestamps. Loopback NFS can omit birth time.
        // Save the dates on the owned object and verify them against native metadata.
        var timestamps = PortableTimestamps(modified: expected.modified, modifiedNanos: expected.modifiedNanos,
                                            created: expected.created, createdNanos: expected.createdNanos)
        let immutableCreation = capabilities.timestampResolution?.immutableCreation == true
        if network {
            // Some shares keep the original server-assigned creation time.
            // Accept that case only when both parts still match after close.
            var original = stat()
            guard fstat(fd, &original) == 0 else { throw ioFailure(.changedTarget) }
            timestamps.observedCreation = original.st_birthtimespec.tv_sec
            timestamps.smbCreationNanos = original.st_birthtimespec.tv_nsec
            try timestamps.write(to: fd)
        }
        if !immutableCreation, capabilities.timestampResolution != nil || capabilities.portableBirthTime {
            if timestamps.hasFraction || capabilities.portableBirthTime || capabilities.timestampResolution?.modified == 2_000_000_000 {
                try timestamps.write(to: fd)
            } else {
                try writeMetadata {
                    let result = fremovexattr(fd, timestampsMarker, 0)
                    return result != 0 && errno == ENOATTR ? 0 : result
                }
            }
        }
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = UInt32(immutableCreation ? ATTR_CMN_MODTIME : ATTR_CMN_CRTIME | ATTR_CMN_MODTIME)
        let modified = timespec(tv_sec: expected.modified, tv_nsec: expected.modifiedNanos)
        var times = immutableCreation ? [modified] : [timespec(tv_sec: expected.created, tv_nsec: expected.createdNanos), modified]
        var unsupportedDates = false
        do {
            try beforeDates()
            try writeMetadata { fsetattrlist(fd, &attributes, &times, MemoryLayout<timespec>.size * times.count, 0) }
        } catch Failure.unsupported where allowUnsupportedDates {
            unsupportedDates = true
        }
        var current = stat()
        guard fstat(fd, &current) == 0 else { throw ioFailure(.changedTarget) }
        if immutableCreation {
            // Inodes without a native creation date can derive it from mtime.
            // Bind the marker to the date reported after the update.
            timestamps.observedCreation = current.st_birthtimespec.tv_sec
            try timestamps.write(to: fd)
        }
        if current.st_flags != nativeFlags { try writeMetadata { fchflags(fd, nativeFlags) } }
        try flush(fd)
        if capabilities.portableBirthTime, !unsupportedDates {
            guard fstat(fd, &current) == 0 else { throw ioFailure(.changedTarget) }
            if timestamps.observesWholeSecondModification(current) {
                timestamps.wholeSecondModification = true
                try timestamps.write(to: fd)
                try flush(fd)
            }
        }
        return unsupportedDates
    }
    private static func verifyMetadata(_ expected: Metadata, at url: URL, symbolicLink: Bool = false,
                                       control: () -> Control = { .proceed },
                                       checkCancellation: () throws -> Void = {},
                                       inspect: (Int32) throws -> Void = { _ in }) throws -> Bool {
        // Some servers/client leases retain directory-enumeration timestamps
        // beyond a short reopen. Never accept a differing timestamp; allow a
        // bounded cache-expiry window before refusing the operation instead.
        let attempts = 65
        for attempt in 0..<attempts {
            try checkCancellation()
            let command = control()
            guard command == .proceed else { throw ControlInterruption(command: command) }
            let (current, exactTimestamps) = try captureMetadata(url, symbolicLink: symbolicLink, inspect: inspect)
            var comparable = expected
            // captureMetadata masks the synthesized SMB hidden bit for dot
            // names. Apply the same rule to metadata saved on a local volume.
            if current.network && url.lastPathComponent.hasPrefix(".") {
                comparable.flags &= ~UInt32(UF_HIDDEN)
            }
            if attributesMatch(current, comparable, exactTimestamps: exactTimestamps) { return true }
            // The captured metadata already identifies the filesystem.
            guard current.network else { return false }
            // Only timestamps are subject to the observed directory cache
            // problem. Other changes must fail immediately, not wait them out.
            var withoutDates = current
            withoutDates.modified = expected.modified; withoutDates.modifiedNanos = expected.modifiedNanos
            withoutDates.created = expected.created; withoutDates.createdNanos = expected.createdNanos
            guard attributesMatch(withoutDates, comparable, exactTimestamps: exactTimestamps) else { return false }
            if attempt + 1 < attempts { Thread.sleep(forTimeInterval: 1) }
            #if OPENCOMMANDER_NAS
            if attempt + 1 == attempts {
                print("METADATA_MISMATCH \(url.lastPathComponent) attrs=\(current.attributes == expected.attributes) acl=\(current.acl == expected.acl) flags=\(current.flags)/\(expected.flags) mode=\(current.mode)/\(expected.mode) modified=\(current.modified).\(current.modifiedNanos)/\(expected.modified).\(expected.modifiedNanos) created=\(current.created).\(current.createdNanos)/\(expected.created).\(expected.createdNanos)")
            }
            #endif
        }
        return false
    }

    /// A private APFS copy still needs the precise dates and mode stored
    /// by an earlier exFAT transfer rather than the mounted volume's mask.
    static func restorePortableExFATMetadata(from source: Int32, to target: Int32) throws -> Bool {
        var sourceVolume = statfs(), targetVolume = statfs()
        guard fstatfs(source, &sourceVolume) == 0,
              filesystemType(sourceVolume) == "exfat" ||
                (isOpenCommanderNTFS(filesystemType(sourceVolume)) && fgetxattr(source, hiddenMarker, nil, 0, 0, 0) == 1),
              fstatfs(target, &targetVolume) == 0, filesystemType(targetVolume) == "apfs",
              fgetxattr(source, modeMarker, nil, 0, 0, 0) > 0 ||
                  fgetxattr(source, timestampsMarker, nil, 0, 0, 0) > 0 else { return false }
        let expected = try metadata(source, network: false).value
        try applyMetadata(expected, to: target, network: false)
        let observed = try metadata(target, network: false)
        guard attributesMatch(observed.value, expected, exactTimestamps: observed.exactTimestamps) else {
            throw Failure.changedTarget
        }
        return true
    }

    static func restorePortableExFATDirectoryMetadata(from source: URL, to target: URL) throws -> Bool {
        guard isExFAT(source), filesystemType(target) == "apfs" else { return false }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let input = open(source.path, flags)
        guard input >= 0 else { throw ioFailure(.changedSource) }
        defer { close(input) }
        let output = open(target.path, flags)
        guard output >= 0 else { throw ioFailure(.changedTarget) }
        defer { close(output) }
        return try restorePortableExFATMetadata(from: input, to: output)
    }
    private static func verifyPrivateSMBRecoveryMetadata(_ expected: Metadata, at url: URL, digest: Data,
                                                         check: () throws -> Void) throws -> Bool {
        try check()
        let (observed, exactTimestamps) = try captureMetadata(url)
        if attributesMatch(observed, expected, exactTimestamps: exactTimestamps) { return true }
        var withPlannedModification = observed
        withPlannedModification.modified = expected.modified
        withPlannedModification.modifiedNanos = expected.modifiedNanos
        // The private rename may reconcile the server's cached write time.
        // Keep the planned destination dates and require exact source bytes,
        // all other source metadata and a stable read of the reconciled entry.
        guard attributesMatch(withPlannedModification, expected, exactTimestamps: exactTimestamps) else { return false }
        let verified = try captureMetadata(url, inspect: { fd in
            guard try sourceDigest(fd, check: check, progress: { _, _ in }) == digest else { throw Failure.changedSource }
        })
        return attributesMatch(verified.value, observed, exactTimestamps: verified.exactTimestamps)
    }
    static func privateDirectory(_ info: stat, at url: URL) -> Bool {
        guard info.st_uid == geteuid() else { return false }
        if info.st_mode & 0o077 == 0 { return true }
        var filesystem = statfs()
        guard statfs(url.path, &filesystem) == 0, info.st_mode & 0o022 == 0 else { return false }
        let type = withUnsafePointer(to: &filesystem.f_fstypename) {
            $0.withMemoryRebound(to: CChar.self, capacity: 16) { String(cString: $0) }
        }
        // The FSKit driver synthesizes 0755 directories even for mkdir(0700).
        // Do not mistake that read/execute mask for a different recovery folder.
        return type == "ntfs" || isOpenCommanderNTFS(type)
    }
    struct CancelRestore: Codable, Equatable {
        let id: UUID
        let plan: Data
    }
    struct NFSModification: Codable {
        let seconds: Int
        let nanoseconds: Int
        var value: timespec { .init(tv_sec: seconds, tv_nsec: nanoseconds) }
    }
    struct Journal: Codable {
        var version = 2
        let id: String
        let source: String
        let target: String
        var device: Int32
        var state: State = .ready
        var entries: [Entry]
        var previousProof: Data?
        var smbReplacementAlias: String?
        var previousMetadataProof: Data?
        var previousNFSModified: NFSModification?
        var previousNFSClaimProvenance: Data?
        var backupReady: Bool?
        var move: Bool?
        var sourceVolume: String?
        var targetVolume: String?
        // Keep the persisted key used by older exFAT jobs. This field binds
        // any supported journal stored privately on APFS.
        var privateExFATJournalParent: String?
        var nfsSourceRetention: Bool?
        var ntfsSourceRetention: Bool?
        // Old journals may already own a private hard link. Only new NTFS
        // renames claim the final name directly with O_EXCL, keeping the
        // AppleDouble attributes attached to a single pathname.
        var directRenameClaim: Bool?
        // NTFS uses a companion per name. For directory copies prefer
        // O_EXCL at the final name unless a private prefix already exists.
        var directTreeClaims: Bool?
        var streamlinedNTFS: Bool?
        var moveProof: Data?
        var moveSidecarProof: Data?
        var quarantineCreated: Bool?
        var cancelCleanupDone: Bool?
        var cancelRestore: CancelRestore?
        var payloadFlushUnconfirmed: Bool?
        var creationProofKey: Data?

        var localLabelCandidate: Bool {
            privateExFATJournalParent != nil && move != true && previousProof == nil &&
                sourceVolume.flatMap(UUID.init(uuidString:)) != nil && targetVolume.flatMap(UUID.init(uuidString:)) != nil
        }
        var hasLoopbackNFSSource: Bool { NASExclusiveCopy.isNFSVolumeToken(sourceVolume) }
        var retainsLoopbackNFSSource: Bool { nfsSourceRetention == true }
        var retainsSMBSourceForExFAT: Bool {
            privateExFATJournalParent != nil && sourceVolume?.hasPrefix("smb:") == true
        }
        var supportsSameDirectoryRename: Bool {
            move == true && previousProof == nil && sourceVolume == targetVolume &&
                (ntfsSourceRetention == true || sourceVolume?.hasPrefix("smb:") == true) &&
                SafeFileOperations.distinctNamesInSameDirectory(URL(fileURLWithPath: source), URL(fileURLWithPath: target))
        }
        var permitsUnconfirmedPayloadFlush: Bool {
            version == 2 && move != true && previousProof == nil && targetVolume?.hasPrefix("smb:") == true
        }
        var isSameShareSMBRestore: Bool {
            permitsUnconfirmedPayloadFlush && sourceVolume == targetVolume && privateExFATJournalParent == nil
        }
    }
    private static func isNFSVolumeToken(_ value: String?) -> Bool {
        value?.hasPrefix("nfs-session:") == true || value?.hasPrefix("nfs-export:") == true
    }
    static func volume(_ url: URL, matching expected: String? = nil) throws -> String? {
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { throw POSIXError(.ENOTCONN) }
        if isLoopbackNFS(info) {
            if expected?.hasPrefix("nfs-session:") != true,
               let identity = VolumeIdentity.loopbackNFSExport(at: url) { return identity }
            // Legacy journals and mounts without an export handle retain
            // the original, deliberately nontransferable mount binding.
            return "nfs-session:" + withUnsafeBytes(of: &info.f_fsid) { Data($0).base64EncodedString() }
        }
        if filesystemType(info) == "smbfs" {
            return withUnsafePointer(to: &info.f_mntfromname) {
                $0.withMemoryRebound(to: CChar.self, capacity: 1024) { "smb:" + String(cString: $0) }
            }
        }
        return try VolumeIdentity.token(at: url)
    }
    private static func quarantine(_ journal: Journal) -> URL {
        let source = URL(fileURLWithPath: journal.source)
        let name: String
        if journal.retainsLoopbackNFSSource {
            // A cross-directory rename that keeps the basename can leave
            // the NFS AppleDouble file behind at the original location.
            name = source.lastPathComponent.caseInsensitiveCompare("original") == .orderedSame ? "retained" : "original"
        } else {
            name = journal.version == 1 ? "original" : source.lastPathComponent
        }
        return source.deletingLastPathComponent()
            .appendingPathComponent(".OpenCommanderMoved-" + journal.id, isDirectory: true)
            .appendingPathComponent(name, isDirectory: false)
    }
    private static func verifyMoveRecovery(_ journal: Journal) throws {
        let sourceParent = URL(fileURLWithPath: journal.source).deletingLastPathComponent()
        let exFATSource = journal.privateExFATJournalParent != nil && isExFAT(sourceParent)
        guard exFATSource || journal.retainsSMBSourceForExFAT ||
                journal.retainsLoopbackNFSSource || journal.ntfsSourceRetention == true else { return }
        guard try volume(sourceParent, matching: journal.sourceVolume) == journal.sourceVolume else { throw Failure.changedSource }
        let root = quarantine(journal).deletingLastPathComponent()
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ioFailure(.changedSource) }
        defer { close(fd) }
        let parent = try directory(sourceParent)
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_dev == parent.st_dev,
              exFATSource || privateDirectory(opened, at: root),
              try owner(fd) == Data(journal.id.utf8) else { throw Failure.changedSource }
    }
    private static func cancellationRecovery(_ journal: Journal) -> URL {
        URL(fileURLWithPath: journal.target).deletingLastPathComponent()
            .appendingPathComponent(".OpenCommanderUndo-" + journal.id, isDirectory: true)
    }
    static func replacementBackup(_ journal: Journal, stage: URL) -> URL {
        let directory = journal.privateExFATJournalParent == nil ? stage : cancellationRecovery(journal)
        return directory.appendingPathComponent("previous", isDirectory: false)
    }
    private static func openTargetRecovery(_ journal: Journal, create: Bool) throws -> Int32 {
        let recovery = cancellationRecovery(journal)
        let device = try verifiedTarget(journal)
        let created = create && mkdir(recovery.path, 0o700) == 0
        if create, !created, errno != EEXIST { throw ioFailure(.changedTarget) }
        let fd = open(recovery.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ioFailure(.changedTarget) }
        do {
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_dev == device,
                  isExFAT(recovery) || privateDirectory(info, at: recovery),
                  try verifiedTarget(journal) == device else { throw Failure.changedTarget }
            let token = Data(journal.id.utf8)
            if created {
                let tagged = token.withUnsafeBytes { fsetxattr(fd, marker, $0.baseAddress, $0.count, 0, XATTR_CREATE) }
                guard tagged == 0 else { throw ioFailure(.unsupported) }
                try synchronize(fd)
                let parent = open(recovery.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard parent >= 0 else { throw ioFailure(.changedTarget) }
                defer { close(parent) }
                try synchronize(parent)
            }
            guard try owner(fd) == token else { throw Failure.changedTarget }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }
    private static let marker = "com.opencommander.exclusive-copy"
    private static let publicationClaim = "com.opencommander.publication-claim"
    private static let replaceClaim = "com.opencommander.replace-lock"
    private static let maclAttribute = "com.apple.macl"
    private static let provenanceAttribute = "com.apple.provenance"
    private static func nfsSidecarName(_ item: URL) -> String { "._" + item.lastPathComponent }

    private static func nfsSidecarProof(_ fd: Int32, name: String, device: Int32) throws -> Data? {
        try sidecarProof(fd, name: name, device: device, failure: .changedSource)
    }

    private static func sidecarProof(_ fd: Int32, name: String, device: Int32,
                                     failure: Failure, allowPrivateAlias: Bool = false) throws -> Data? {
        let file = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if file < 0, errno == ENOENT { return nil }
        guard file >= 0 else { throw ioFailure(failure) }
        defer { close(file) }
        var info = stat()
        var header = [UInt8](repeating: 0, count: 8)
        guard fstat(file, &info) == 0, info.st_dev == device, info.st_mode & S_IFMT == S_IFREG,
              (info.st_nlink == 1 || (allowPrivateAlias && info.st_nlink == 2)),
              info.st_size >= 26, info.st_size <= 64 * 1024 * 1024,
              pread(file, &header, header.count, 0) == header.count,
              header == [0, 5, 22, 7, 0, 2, 0, 0] else { throw failure }
        let proof = try hash(file, size: info.st_size, changed: failure)
        var current = stat()
        guard fstatat(fd, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
              current.st_dev == info.st_dev, current.st_ino == info.st_ino,
              current.st_size == info.st_size, current.st_ctimespec.tv_sec == info.st_ctimespec.tv_sec,
              current.st_ctimespec.tv_nsec == info.st_ctimespec.tv_nsec else { throw failure }
        return proof
    }

    private static func verifyRetainedNFSSidecar(_ journal: Journal) throws {
        try verifyMoveRecovery(journal)
        let source = URL(fileURLWithPath: journal.source), retained = quarantine(journal)
        let parent = open(source.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw ioFailure(.changedSource) }
        defer { close(parent) }
        let recovery = open(retained.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard recovery >= 0 else { throw ioFailure(.changedSource) }
        defer { close(recovery) }
        var parentInfo = stat(), recoveryInfo = stat(), original = stat()
        guard fstat(parent, &parentInfo) == 0, fstat(recovery, &recoveryInfo) == 0,
              parentInfo.st_dev == recoveryInfo.st_dev, try owner(recovery) == Data(journal.id.utf8),
              fstatat(parent, source.lastPathComponent, &original, AT_SYMLINK_NOFOLLOW) != 0,
              errno == ENOENT else { throw Failure.changedSource }
        let oldName = nfsSidecarName(source), newName = nfsSidecarName(retained)
        let oldProof = try nfsSidecarProof(parent, name: oldName, device: parentInfo.st_dev)
        let newProof = try nfsSidecarProof(recovery, name: newName, device: parentInfo.st_dev)
        guard oldProof == nil, newProof == journal.moveSidecarProof else { throw Failure.changedSource }
    }
    private static func directory(_ url: URL, reportMissing: Bool = false) throws -> stat {
        var current = URL(fileURLWithPath: "/"), info = stat()
        for part in url.pathComponents.dropFirst() {
            current.appendPathComponent(part, isDirectory: true)
            guard lstat(current.path, &info) == 0 else {
                if reportMissing, errno == ENOENT { throw POSIXError(.ENOENT) }
                throw ioFailure(.unsafePath)
            }
            guard info.st_mode & S_IFMT == S_IFDIR else { throw Failure.unsafePath }
        }
        return info
    }
    private static func hash(_ fd: Int32, size: off_t, changed: Failure,
                             check: () throws -> Void = {},
                             onBlock: (UnsafeRawBufferPointer, off_t) throws -> Void = { _, _ in },
                             progress: (Int64) throws -> Void = { _ in },
                             readIOFallback: () throws -> Data? = { nil }) throws -> Data {
        guard size >= 0 else { throw changed }
        var sum = SHA256(), buffer = [UInt8](repeating: 0, count: max(1, Int(min(size, 1024 * 1024)))), offset: off_t = 0
        // On SMB, an extra read at EOF can stall even after all payload
        // bytes arrived. Hash exactly the known size and recheck it below.
        while offset < size {
            try check()
            let count = Int(min(off_t(buffer.count), size - offset))
            do {
                try readExactBlock(fd, into: &buffer, count: count, offset: offset, shortRead: changed)
            } catch let error as POSIXError where error.code == .EIO {
                if let digest = try readIOFallback() { return digest }
                throw error
            }
            try buffer.withUnsafeBytes { try onBlock(UnsafeRawBufferPointer(rebasing: $0[..<count]), offset) }
            sum.update(data: Data(buffer.prefix(count))); offset += off_t(count)
            try progress(Int64(offset))
        }
        try check()
        var current = stat()
        guard fstat(fd, &current) == 0 else { throw ioFailure(changed) }
        guard current.st_size == size else { throw changed }
        return Data(sum.finalize())
    }
    private static func verifyCompletedMountedFile(_ fd: Int32, url: URL, entry: Entry,
                                                   check: () throws -> Void) throws -> Bool? {
#if targetEnvironment(macCatalyst)
        guard entry.complete, entry.owned, !entry.directory, entry.offset == entry.size,
              let digest = entry.digest else { return nil }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_size == entry.size,
              opened.st_mode & S_IFMT == S_IFREG, opened.st_nlink == 1 else { throw Failure.changedTarget }
        guard let verified = try ExternalRclonePlaces.verifyGoogleReadback(url, expectedSize: entry.size,
                                                                           digest: digest, check: check) else { return nil }
        var named = stat(), current = stat()
        guard fstat(fd, &current) == 0, lstat(url.path, &named) == 0 else { throw Failure.changedTarget }
        func sameEntry(_ info: stat) -> Bool {
            info.st_dev == opened.st_dev && info.st_ino == opened.st_ino && info.st_mode == opened.st_mode &&
                info.st_nlink == 1 && info.st_size == opened.st_size &&
                info.st_mtimespec.tv_sec == opened.st_mtimespec.tv_sec &&
                info.st_mtimespec.tv_nsec == opened.st_mtimespec.tv_nsec &&
                info.st_ctimespec.tv_sec == opened.st_ctimespec.tv_sec &&
                info.st_ctimespec.tv_nsec == opened.st_ctimespec.tv_nsec
        }
        guard sameEntry(named), sameEntry(current) else { throw Failure.changedTarget }
        return verified
#else
        return nil
#endif
    }
    private static func linkMatches(_ url: URL, descriptor: Int32, target: Data, inode: ino_t? = nil) throws -> Bool {
        var opened = stat()
        guard fstat(descriptor, &opened) == 0, opened.st_mode & S_IFMT == S_IFLNK else { return false }
        let link = try NativeSymbolicLink(at: url)
        return link.device == opened.st_dev && link.inode == opened.st_ino &&
            (inode == nil || inode == link.inode) && link.target == target
    }

    private static func targetContentsMatch(_ fd: Int32, entry: Entry, mountedPath: URL? = nil,
                                            check: () throws -> Void = {},
                                            progress: (Int64) throws -> Void = { _ in }) throws -> Bool {
        guard let digest = entry.digest else { return false }
        if let target = entry.symbolicLink {
            try check()
            guard let mountedPath else { throw Failure.changedTarget }
            return try linkMatches(mountedPath, descriptor: fd, target: target)
        }
        do {
            return try hash(fd, size: entry.size, changed: .changedTarget, check: check, progress: progress,
                            readIOFallback: {
                guard let mountedPath,
                      let verified = try verifyCompletedMountedFile(fd, url: mountedPath, entry: entry, check: check) else {
                    return nil
                }
                guard verified else { throw Failure.changedTarget }
                try progress(entry.size)
                return digest
            }) == digest
        } catch Failure.changedTarget {
            return false
        }
    }
    private static func useUncachedSMBPayload(_ fd: Int32, size: Int64, smb: Bool) throws -> Bool {
        guard smb, size > 1024 * 1024 else { return false }
        // Bypass the client data cache on large SMB payloads. A successful
        // flush alone does not establish that the correct bytes were stored.
        try disableDataCache(fd)
        return true
    }
    private static func disableDataCache(_ fd: Int32) throws {
        while fcntl(fd, F_NOCACHE, 1) == -1 {
            let code = errno
            if code == EINTR { continue }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }
    private static func useUncachedSMBSource(_ fd: Int32, size: Int64) throws {
        guard size > 1024 * 1024 else { return }
        var filesystem = statfs()
        guard fstatfs(fd, &filesystem) == 0 else { throw ioFailure(.changedSource) }
        // The source's cached bytes can predate a server-side change or
        // repair and disagree with the independently read destination.
        _ = try useUncachedSMBPayload(fd, size: size, smb: filesystemType(filesystem) == "smbfs")
    }
    private static func sourceDigest(_ url: URL, check: () throws -> Void = {}, progress: (Int64, Int64) throws -> Void = { _, _ in }) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw ioFailure(.changedSource) }
        defer { close(fd) }
        return try sourceDigest(fd, check: check, progress: progress)
    }
    private static func sourceDigest(_ fd: Int32, check: () throws -> Void,
                                     onBlock: (UnsafeRawBufferPointer, off_t) throws -> Void = { _, _ in },
                                     progress: (Int64, Int64) throws -> Void = { _, _ in }) throws -> Data {
        var before = stat(), after = stat()
        guard fstat(fd, &before) == 0 else { throw ioFailure(.changedSource) }
        guard before.st_mode & S_IFMT == S_IFREG else { throw Failure.changedSource }
        try useUncachedSMBSource(fd, size: before.st_size)
        try check()
        try progress(0, before.st_size)
        let result = try hash(fd, size: before.st_size, changed: .changedSource, check: check,
                              onBlock: onBlock, progress: { try progress($0, before.st_size) })
        guard fstat(fd, &after) == 0 else { throw ioFailure(.changedSource) }
        guard before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else { throw Failure.changedSource }
        return result
    }
    private static func save(_ value: Journal, _ stage: URL) throws {
        let encoded = try JSONEncoder().encode(value)
        guard encoded.count <= 64 * 1024 * 1024 else { throw Failure.unsupported }
        let journal = stage.appendingPathComponent("exclusive.json", isDirectory: false)
        try encoded.write(to: journal, options: .atomic)
        let fd = open(journal.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw Failure.invalidJournal }
        defer { close(fd) }
        try synchronize(fd)
        let parent = open(stage.path, O_RDONLY | O_NOFOLLOW)
        guard parent >= 0 else { throw Failure.invalidJournal }
        defer { close(parent) }
        try synchronize(parent)
    }
    private static func proof(_ url: URL, check: () throws -> Void = {}) throws -> Data {
        try contentProof(url, canonicalNames: false, check: check).literal
    }
    private struct ContentProof {
        let literal: Data
        let canonical: Data?

        func matches(_ other: ContentProof) -> Bool {
            literal == other.literal || canonical.map { $0 == other.canonical } == true
        }
    }

    private static func usesAppleDouble(at folder: URL) -> Bool {
        var filesystem = statfs()
        return statfs(folder.path, &filesystem) == 0 && NativeDirectoryContents.usesAppleDouble(filesystem)
    }

    /// macOS can overwrite a regular ._ file when creating or setting
    /// attributes on its namesake. Reserve this namespace before publishing.
    private static func verifyCompanionName(for target: URL) throws {
        let parent = target.deletingLastPathComponent()
        let fd = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ioFailure(.changedTarget) }
        defer { close(fd) }
        let name = target.lastPathComponent
        var existing = stat()
        if name.hasPrefix("._") {
            let sibling = String(name.dropFirst(2))
            if !["", ".", ".."].contains(sibling) {
                guard fstatat(fd, sibling, &existing, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else {
                    throw Failure.unsupported
                }
            }
        }
        let companion = "._" + name
        if fstatat(fd, companion, &existing, AT_SYMLINK_NOFOLLOW) == 0 {
            guard existing.st_mode & S_IFMT == S_IFREG,
                  NativeDirectoryContents.isAppleDoubleCompanion(companion, in: fd, entry: existing) else {
                throw Failure.unsupported
            }
        } else if errno != ENOENT {
            throw ioFailure(.unsupported)
        }
    }
    private static func contentProof(_ url: URL, canonicalNames: Bool, check: () throws -> Void) throws -> ContentProof {
        var literal = SHA256()
        var canonical = canonicalNames ? SHA256() : nil
        func updateName(_ path: String, directory: Bool, hash: inout SHA256) {
            let name = Data(path.utf8)
            hash.update(data: Data("\(name.count):\(directory):".utf8))
            hash.update(data: name)
        }
        func visit(_ item: URL, _ relative: String) throws {
            try check()
            var info = stat()
            guard lstat(item.path, &info) == 0 else { throw ioFailure(.changedTarget) }
            let dir = info.st_mode & S_IFMT == S_IFDIR
            guard dir || info.st_mode & S_IFMT == S_IFREG else { throw Failure.unsupported }
            updateName(relative, directory: dir, hash: &literal)
            if var normalized = canonical {
                updateName(relative.precomposedStringWithCanonicalMapping, directory: dir, hash: &normalized)
                canonical = normalized
            }
            if dir {
                let children = try NativeDirectoryContents.children(of: item, check: check).sorted { $0.lastPathComponent < $1.lastPathComponent }
                if canonicalNames {
                    let names = children.map { $0.lastPathComponent.precomposedStringWithCanonicalMapping }
                    guard Set(names).count == names.count else { throw Failure.unsupported }
                }
                let count = Data("\(children.count):".utf8)
                literal.update(data: count)
                canonical?.update(data: count)
                for child in children { try visit(child, relative + "/" + child.lastPathComponent) }
            } else {
                let digest = try sourceDigest(item, check: check)
                literal.update(data: digest)
                canonical?.update(data: digest)
            }
        }
        try visit(url, "")
        return ContentProof(literal: Data(literal.finalize()), canonical: canonical.map { Data($0.finalize()) })
    }
    struct PlanningVolumes: Codable, Equatable {
        let source: String?
        let target: String?

        var usesSMB: Bool { source?.hasPrefix("smb:") == true || target?.hasPrefix("smb:") == true }

        func verify(source: String?, target: String?) throws {
            guard self.target == target else { throw DurableFileCopy.Failure.targetVolumeChanged }
            guard self.source == source else { throw DurableFileCopy.Failure.sourceVolumeChanged }
        }
    }

    static func matchesSMBReplacementAlias(_ alias: String, targetName: String) -> Bool {
        SafeFileOperations.validNewFileName(alias) && !alias.utf8.elementsEqual(targetName.utf8) &&
            alias.precomposedStringWithCanonicalMapping.compare(targetName.precomposedStringWithCanonicalMapping,
                                                               options: .caseInsensitive) == .orderedSame
    }

    // NTFS reserves Windows punctuation and macOS owns the ._ namespace.
    // Preserve even real AppleDouble payloads as ordinary, byte-exact files.
    // Reserve literal %XX sequences so e.g. a? and a%3F remain distinct.
    static func ntfsCopyName(_ name: String) -> String {
        let bytes = Array(name.utf8)
        let hex = Array("0123456789ABCDEF".utf8)
        var end = bytes.count
        while end > 0 && (bytes[end - 1] == 32 || bytes[end - 1] == 46) { end -= 1 }
        var result = [UInt8]()
        for (i, byte) in bytes.enumerated() {
            if byte < 32 || i >= end || (i == 0 && bytes.starts(with: [46, 95])) ||
                [34, 42, 58, 60, 62, 63, 92, 124].contains(byte) ||
                (byte == 37 && i + 2 < bytes.count && hex.contains(bytes[i+1]) && hex.contains(bytes[i+2])) {
                result += [37, hex[Int(byte >> 4)], hex[Int(byte & 15)]]
            } else {
                result.append(byte)
            }
        }
        return String(decoding: result, as: UTF8.self)
    }

    /// exFAT cannot link a prefix out of the APFS recovery journal.
    /// Keep a bounded set of exclusive, same-volume files open for this
    /// attempt only. Never adopt a temporary name found on a later retry.
    final class EarlyExFAT {
        private var pending: [Int: (url: URL, fd: Int32)] = [:]
        private var job: String?

        private func owns(_ url: URL, _ fd: Int32) -> Bool {
            var named = stat(), held = stat()
            return fstat(fd, &held) == 0 && lstat(url.path, &named) == 0 &&
                named.st_mode & S_IFMT == S_IFREG && named.st_nlink == 1 &&
                named.st_dev == held.st_dev && named.st_ino == held.st_ino
        }

        fileprivate func make(_ parent: URL, device: dev_t, job: String, index: Int) throws -> Int32 {
            guard self.job == nil || self.job == job, pending[index] == nil else { throw Failure.invalidJournal }
            let url = parent.appendingPathComponent(".OpenCommander-Prefix-" + UUID().uuidString, isDirectory: false)
            let directory = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard directory >= 0 else { throw ioFailure(.changedTarget) }
            defer { close(directory) }
            var target = stat()
            guard fstat(directory, &target) == 0, target.st_dev == device else { throw Failure.changedTarget }
            let fd = openat(directory, url.lastPathComponent, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw ioFailure(.conflict) }
            self.job = job
            pending[index] = (url, fd)
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_dev == device, owns(url, fd) else { throw Failure.changedTarget }
            return fd
        }

        fileprivate func publish(_ destination: URL, job: String, index: Int) throws -> Int32? {
            guard let file = pending[index] else { return nil }
            guard self.job == job, owns(file.url, file.fd) else { throw Failure.changedTarget }
            guard renamex_np(file.url.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
                if errno == ENOTSUP || errno == EINVAL { discard(); return nil }
                throw ioFailure(.conflict)
            }
            pending.removeValue(forKey: index)
            // exFAT can assign a new file ID after moving a directory entry.
            guard owns(destination, file.fd) else { close(file.fd); throw Failure.changedTarget }
            return file.fd
        }

        func discard() {
            for (_, file) in pending {
                if owns(file.url, file.fd) { _ = unlink(file.url.path) }
                close(file.fd)
            }
            pending.removeAll()
        }
        deinit { discard() }
    }

    static func create(source: URL, target: URL, journalParent: URL, replace: Bool = false, move: Bool = false,
                       privateExFATJournal: Bool = false, privateLoopbackNFSJournal: Bool = false,
                       allowLocalTreeCopy: Bool = false,
                       selectedSource: SelectedFileIdentity? = nil,
                       verifiedSourceInventory: [String: Data]? = nil,
                       verifiedSourceFingerprint: Data? = nil,
                       check: () throws -> Void = {}, expectedPlanningVolumes: PlanningVolumes? = nil,
                       smbReplacementAlias: String? = nil,
                       requiredSMBEndpoints: (source: Bool, target: Bool) = (false, false),
                       bindPlanningVolumes: (PlanningVolumes) throws -> Void = { _ in },
                       operationID: UUID? = nil, extraNTFSChecks: Bool = false, earlyProgress: ((Int64) -> Void)? = nil,
                       earlyExFAT: EarlyExFAT? = nil, planningProgress: (Int) -> Void = { _ in }) throws -> URL {
        try check()
        let sourceParent = source.deletingLastPathComponent()
        _ = try directory(sourceParent)
        if move && CommanderFileProperties.isReadOnlyFileSystem(at: sourceParent) { throw POSIXError(.EROFS) }
        let targetParent = target.deletingLastPathComponent()
        let parent = try directory(targetParent)
        let exFATTarget = isExFAT(targetParent) || filesystemType(targetParent) == "msdos"
        if exFATTarget, target.lastPathComponent.utf16.count > exFATMetadataNameLimit {
            throw Failure.exFATNameTooLong
        }
        let appleDoubleTarget = usesAppleDouble(at: targetParent)
        let appleDoubleSource = usesAppleDouble(at: sourceParent)
        let localTreeCopy = allowLocalTreeCopy && privateExFATJournal && appleDoubleSource &&
            !move && filesystemType(targetParent) == "apfs"
        if appleDoubleTarget { try verifyCompanionName(for: target) }
        let journalParentInfo = try directory(journalParent)
        let targetVolume = try volume(targetParent, matching: expectedPlanningVolumes?.target)
        let sourceVolume = try volume(sourceParent, matching: expectedPlanningVolumes?.source)
        if requiredSMBEndpoints.target, targetVolume?.hasPrefix("smb:") != true {
            throw DurableFileCopy.Failure.targetVolumeChanged
        }
        if requiredSMBEndpoints.source, sourceVolume?.hasPrefix("smb:") != true {
            throw DurableFileCopy.Failure.sourceVolumeChanged
        }
        try expectedPlanningVolumes?.verify(source: sourceVolume, target: targetVolume)
        let planningVolumes = PlanningVolumes(source: sourceVolume, target: targetVolume)
        if planningVolumes.usesSMB { try bindPlanningVolumes(planningVolumes) }
        let nfsSourceRetention = move && isLoopbackNFS(sourceParent) && filesystemType(targetParent) == "apfs"
        let ntfsSourceRetention = move && isFSKitNTFS(sourceParent)
        if ntfsSourceRetention, sourceVolume?.hasPrefix("ntfs:") != true { throw Failure.unsafePath }
        let privateJournal = privateExFATJournal || privateLoopbackNFSJournal
        if privateJournal {
            let supported = privateLoopbackNFSJournal
                ? usesPrivateLoopbackNFSJournal(from: sourceParent, to: targetParent, move: move)
                : usesPrivateExFATJournal(from: sourceParent, to: targetParent, move: move, replace: replace)
            guard targetVolume != nil, !move || sourceVolume != nil,
                  supported,
                  filesystemType(journalParent) == "apfs", journalParentInfo.st_uid == geteuid(),
                  journalParentInfo.st_mode & 0o077 == 0 else { throw Failure.unsafePath }
        }
        guard source.path != target.path, !target.path.hasPrefix(source.path + "/") else { throw Failure.unsafePath }
        var occupied = stat()
        let exists = lstat(target.path, &occupied) == 0
        if !exists, errno != ENOENT { throw ioFailure(.conflict) }
        if exists, !replace { throw Failure.conflict }
        let allowsLinkCopy = !move && !replace && supportsExclusiveLinkCopy(to: targetParent)
        if let smbReplacementAlias {
            guard exists, replace, requiredSMBEndpoints.target,
                  matchesSMBReplacementAlias(smbReplacementAlias, targetName: target.lastPathComponent) else {
                throw Failure.changedTarget
            }
        }
        // A replacement backup must remain on the same volume. This is a
        // private destination, never an ordinary rename onto a public target.
        if exists, !privateJournal {
            guard journalParentInfo.st_dev == parent.st_dev else { throw Failure.unsafePath }
        }
        let previous = exists ? try proof(target, check: check) : nil
        let previousMetadata = exists ? try rootFingerprint(target, checkCancellation: check) : nil
        if exists { guard try proof(target, check: check) == previous else { throw Failure.changedTarget } }
        let previousNFSModified = exists && isLoopbackNFS(targetParent) ?
            NFSModification(seconds: occupied.st_mtimespec.tv_sec, nanoseconds: occupied.st_mtimespec.tv_nsec) : nil
        let id = (operationID ?? UUID()).uuidString
        let stage = journalParent.appendingPathComponent(".OpenCommanderExclusive-" + id, isDirectory: true)
        var journal = Journal(id: id, source: source.path, target: target.path, device: parent.st_dev, entries: [],
                              previousProof: previous, smbReplacementAlias: smbReplacementAlias,
                              previousMetadataProof: previousMetadata, previousNFSModified: previousNFSModified, move: move,
                              sourceVolume: sourceVolume, targetVolume: targetVolume,
                              privateExFATJournalParent: privateJournal ? journalParent.path : nil,
                              nfsSourceRetention: nfsSourceRetention ? true : nil,
                              ntfsSourceRetention: ntfsSourceRetention ? true : nil,
                              directRenameClaim: ntfsSourceRetention && !replace &&
                                  SafeFileOperations.distinctNamesInSameDirectory(source, target) ? true : nil,
                              creationProofKey: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
        // Start writing during the first read. Bound speculative work before
        // the recovery manifest exists and never write to public names here.
        let stream = earlyProgress != nil && !move && !replace && operationID == nil &&
            !privateJournal && filesystemType(sourceParent) == "apfs" &&
            !SafeFileOperations.providerLocation(source) && usesPreparedFilePublication(journal, at: targetParent)
        let streamExFAT = earlyExFAT != nil && earlyProgress != nil && privateExFATJournal &&
            !move && !replace && operationID == nil && verifiedSourceInventory == nil && verifiedSourceFingerprint == nil &&
            filesystemType(sourceParent) == "apfs" && isExFAT(targetParent) && !SafeFileOperations.providerLocation(source)
        var prepared: Int64 = 0
        var preparedFiles = 0
        var stageFD: Int32 = -1
        func sameStage() -> Bool {
            var current = stat(), opened = stat()
            return fstat(stageFD, &opened) == 0 && lstat(stage.path, &current) == 0 &&
                current.st_dev == parent.st_dev && opened.st_dev == current.st_dev &&
                opened.st_ino == current.st_ino && privateDirectory(opened, at: stage)
        }
        var saved = false
        defer {
            if stageFD >= 0 {
                if !saved && sameStage() { try? FileManager.default.removeItem(at: stage) }
                close(stageFD)
            }
        }
        var entries: [Entry] = []
        var plannedFiles = 0
        let portable = !move && !replace && operationID == nil && verifiedSourceInventory == nil &&
            verifiedSourceFingerprint == nil && isFSKitNTFS(targetParent) && filesystemType(sourceParent) == "apfs"
        func visit(_ url: URL, _ relative: String, _ original: String = "") throws {
            let originalPath = original.utf8.elementsEqual(relative.utf8) ? nil : original
            try check()
            guard entries.count < 100_000 else { throw Failure.unsupported }
            if exFATTarget, !relative.isEmpty, url.lastPathComponent.utf16.count > exFATMetadataNameLimit {
                throw Failure.exFATNameTooLong
            }
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw ioFailure(.changedSource) }
            if relative.isEmpty, let selectedSource, !selectedSource.matches(info, at: url) {
                throw SelectedFileIdentity.Mismatch()
            }
            let isDirectory = info.st_mode & S_IFMT == S_IFDIR
            if info.st_mode & S_IFMT == S_IFLNK {
                guard allowsLinkCopy, verifiedSourceInventory == nil else { throw Failure.unsupported }
                let link = try NativeSymbolicLink(at: url)
                let metadata = try captureMetadata(url, symbolicLink: true) { fd in
                    guard try linkMatches(url, descriptor: fd, target: link.target, inode: link.inode) else {
                        throw Failure.changedSource
                    }
                }.value
                entries.append(Entry(path: relative, directory: false, size: 0,
                    digest: Data(SHA256.hash(data: link.target)), metadata: metadata, symbolicLink: link.target, originalPath: originalPath))
                plannedFiles += 1
                planningProgress(plannedFiles)
                return
            }
            guard isDirectory || info.st_mode & S_IFMT == S_IFREG else { throw Failure.unsupported }
            let publishedName = relative.isEmpty ? target.lastPathComponent : (relative as NSString).lastPathComponent
            if !isDirectory, localTreeCopy, publishedName.hasPrefix("._") {
                // macOS refuses the leaf ownership xattr for this spelling.
                // An APFS tree can instead publish its entire private stage.
                throw NeedsLocalTreeCopy(volumes: planningVolumes)
            }
            if !isDirectory, (appleDoubleTarget && publishedName.hasPrefix("._")) ||
                (move && appleDoubleSource && url.lastPathComponent.hasPrefix("._")) {
                // Publishing on this volume requires a per-entry ownership
                // xattr. A move must also be able to restore its source.
                throw Failure.unsupported
            }
            var digest: Data?, prefix: Int64?
            let attributes = try captureMetadata(url, inspect: { fd in
                var opened = stat()
                guard fstat(fd, &opened) == 0 else { throw ioFailure(.changedSource) }
                guard opened.st_dev == info.st_dev, opened.st_ino == info.st_ino,
                      opened.st_mode & S_IFMT == info.st_mode & S_IFMT,
                      isDirectory || opened.st_size == info.st_size else { throw Failure.changedSource }
                guard !isDirectory else { return }
                let budget: Int64 = 64 * 1024 * 1024
                // Empty files must not consume the early-copy allowance. Keep
                // small-file sync costs bounded but keep streaming larger leaves
                // even when a tiny metadata file happens to sort first.
                if streamExFAT, let earlyExFAT, !relative.isEmpty, info.st_size > 0,
                   prepared < budget, preparedFiles < 4 {
                    let output = try earlyExFAT.make(targetParent, device: parent.st_dev, job: id, index: entries.count)
                    digest = try sourceDigest(fd, check: check, onBlock: { block, offset in
                        guard prepared < budget else { return }
                        let block = UnsafeRawBufferPointer(rebasing: block.prefix(Int(budget - prepared)))
                        try writeAll(output, bytes: block, offset: offset)
                        prepared += Int64(block.count)
                        earlyProgress?(prepared)
                    })
                    preparedFiles += 1
                    return
                }
                guard stream, !relative.isEmpty, info.st_size > 0, prepared < budget, preparedFiles < 256,
                      !portable || extraNTFSChecks || preparedFiles < 4 || info.st_size >= 1024 * 1024 else {
                    digest = try sourceDigest(fd, check: check)
                    return
                }
                if stageFD < 0 {
                    guard mkdir(stage.path, 0o700) == 0 else { throw ioFailure(.conflict) }
                    stageFD = open(stage.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard stageFD >= 0, sameStage() else { throw Failure.unsafePath }
                }
                let leaf = Entry(path: relative, directory: false, size: info.st_size)
                guard let (_, output, _, _) = try openPreparedFile(stageFD, index: entries.count,
                    journal: journal, preparing: leaf, create: true, fault: { _ in }) else { throw Failure.changedTarget }
                defer { close(output) }
                digest = try sourceDigest(fd, check: check, onBlock: { block, offset in
                    guard prepared < budget else { return }
                    let block = UnsafeRawBufferPointer(rebasing: block.prefix(Int(budget - prepared)))
                    try writeAll(output, bytes: block, offset: offset)
                    prepared += Int64(block.count)
                    prefix = offset + Int64(block.count)
                    earlyProgress?(prepared)
                })
                try synchronize(output)
                preparedFiles += 1
            }).value
            if let verifiedSourceInventory {
                guard let planned = isDirectory ? Data() : digest,
                      verifiedSourceInventory[relative] == planned else { throw Failure.changedSource }
            }
            entries.append(Entry(path: relative, directory: isDirectory, size: isDirectory ? 0 : info.st_size,
                                 digest: digest, metadata: attributes, preparedBytes: prefix, originalPath: originalPath))
            if isDirectory {
                if portable || streamExFAT {
                    // Sort raw APFS names before creating URLs. Avoid a stat
                    // per child and repeated path conversions in the comparator.
                    let fd = open(url.path, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_RDONLY)
                    guard fd >= 0 else { throw ioFailure(.changedSource) }
                    let names: [String]
                    do {
                        defer { close(fd) }
                        names = try NativeDirectoryContents.names(in: fd, check: check)
                    }
                    if !portable {
                        let folded = Set(names.map { $0.lowercased() })
                        guard !folded.contains(where: { $0.hasPrefix("._") && folded.contains(String($0.dropFirst(2))) }) else {
                            throw Failure.unsupported
                        }
                    }
                    for name in names.sorted() {
                        let output = portable ? ntfsCopyName(name) : name
                        try visit(url.appendingPathComponent(name, isDirectory: false),
                                  relative.isEmpty ? output : relative + "/" + output,
                                  original.isEmpty ? name : original + "/" + name)
                    }
                    return
                }
                let children = try NativeDirectoryContents.children(of: url, check: check)
                if appleDoubleTarget {
                    let names = Set(children.map { $0.lastPathComponent.lowercased() })
                    guard !names.contains(where: { $0.hasPrefix("._") && names.contains(String($0.dropFirst(2))) }) else {
                        throw Failure.unsupported
                    }
                }
                for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    let name = child.lastPathComponent
                    let output = name
                    try visit(child, relative.isEmpty ? output : relative + "/" + output,
                              original.isEmpty ? name : original + "/" + name)
                }
            } else {
                plannedFiles += 1
                planningProgress(plannedFiles)
            }
        }
        try visit(source, "")
        if let verifiedSourceInventory, verifiedSourceInventory.count != entries.count { throw Failure.changedSource }
        if let verifiedSourceFingerprint, try entryFingerprint(entries) != verifiedSourceFingerprint {
            throw Failure.changedSource
        }
        try check()
        if planningVolumes.usesSMB {
            try planningVolumes.verify(source: volume(sourceParent, matching: sourceVolume),
                                       target: volume(targetParent, matching: targetVolume))
        }
        try check()
        try selectedSource?.verify(at: source)
        journal.entries = entries
        if portable && entries.first?.directory == true {
            journal.directTreeClaims = true
            if !extraNTFSChecks { journal.streamlinedNTFS = true }
        }
        if operationID != nil {
            // The rename Undo lock protects this private parent. Publish a
            // complete journal at the stable path before touching either name.
            let pending = journalParent.appendingPathComponent(".OpenCommanderPreparingUndo-" + UUID().uuidString, isDirectory: true)
            guard mkdir(pending.path, 0o700) == 0 else { throw ioFailure(.conflict) }
            try save(journal, pending)
            try check()
            let fd = open(journalParent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw ioFailure(.invalidJournal) }
            defer { close(fd) }
            var occupied = stat()
            guard fstatat(fd, stage.lastPathComponent, &occupied, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT,
                  renameat(fd, pending.lastPathComponent, fd, stage.lastPathComponent) == 0 else { throw ioFailure(.conflict) }
            try synchronize(fd)
        } else {
            if stageFD >= 0 {
                guard sameStage() else { throw Failure.changedTarget }
            } else {
                guard mkdir(stage.path, 0o700) == 0 else { throw ioFailure(.conflict) }
            }
            try save(journal, stage)
            saved = true
        }
        return stage
    }
    /// Read-only outer queue integration. Mutable byte offsets and device IDs
    /// are deliberately excluded from the immutable ownership plan.
    static func inspect(_ stage: URL) throws -> Journal { try readJournal(stage) }

    private static func renameReversal(_ forward: Journal, stage: URL, entryID: UUID) throws -> URL {
        let parent = URL(fileURLWithPath: forward.source).deletingLastPathComponent()
        guard forward.supportsSameDirectoryRename,
              forward.state == .completed || forward.state == .moving,
              parent.path == stage.deletingLastPathComponent().path,
              forward.id != entryID.uuidString,
              try volume(parent, matching: forward.sourceVolume) == forward.sourceVolume else {
            throw Failure.invalidJournal
        }
        return stage.appendingPathComponent(".OpenCommanderExclusive-" + entryID.uuidString, isDirectory: true)
    }

    private static func inspectRenameReversal(_ reverse: URL, forward: Journal) throws -> Journal? {
        var info = stat()
        if lstat(reverse.path, &info) != 0 {
            guard errno == ENOENT else { throw ioFailure(.invalidJournal) }
            return nil
        }
        let result = try readJournal(reverse)
        guard result.source == forward.target, result.target == forward.source,
              result.sourceVolume == forward.targetVolume, result.targetVolume == forward.sourceVolume,
              result.supportsSameDirectoryRename,
              result.entries.count == forward.entries.count,
              zip(result.entries, forward.entries).allSatisfy({ reversal, original in
                  guard let actual = reversal.metadata, let expected = original.targetMetadata else { return false }
                  return reversal.path == original.path && reversal.directory == original.directory &&
                      reversal.size == original.size && reversal.digest == original.digest && reversal.symbolicLink == original.symbolicLink &&
                      attributesMatch(actual, expected, exactTimestamps: false)
              }) else {
            throw Failure.invalidJournal
        }
        return result
    }

    static func renameUndoCompleted(_ stage: URL, entryID: UUID, check: () throws -> Void) throws -> Bool {
        let forward = try readJournal(stage)
        let reverse = try renameReversal(forward, stage: stage, entryID: entryID)
        guard let result = try inspectRenameReversal(reverse, forward: forward),
              result.state == .completed || result.state == .moving else { return false }
        try verifyCompletedCopy(result, stage: reverse, previousFingerprint: nil, moving: true, checkCancellation: check)
        return true
    }

    static func reverseRename(_ stage: URL, entryID: UUID, check: () throws -> Void) throws -> Bool {
        let lock = try VolumeIdentity.openVerifiedStageLock(stage, named: "rename-undo.lock") { info in
            guard privateDirectory(info, at: stage) else { throw Failure.invalidJournal }
            _ = try verifiedTarget(readBaseJournal(stage).journal)
        }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw ioFailure(.conflict) }
        defer { _ = flock(lock, LOCK_UN) }
        let forward = try readJournal(stage)
        let reverse = try renameReversal(forward, stage: stage, entryID: entryID)
        let source = URL(fileURLWithPath: forward.target)
        func verifiedReverseSource() throws -> SelectedFileIdentity {
            let fd = try openOwnedTarget(source, entry: forward.entries[0], device: verifiedTarget(forward),
                                         token: Data(forward.id.utf8), targetReadbackFailure: { _ in })
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0,
                  forward.entries[0].ownedInode.map({ $0 == info.st_ino }) != false else { throw ioFailure(.changedSource) }
            return SelectedFileIdentity(info).bindingNTFSVolume(at: source)
        }
        if try inspectRenameReversal(reverse, forward: forward) == nil {
            if forward.state == .moving, !SafeFileOperations.exists(quarantine(forward)) { return false }
            try verifyCompletedCopy(forward, stage: stage, previousFingerprint: nil, moving: true, checkCancellation: check)
            let inventory = try Dictionary(uniqueKeysWithValues: forward.entries.map { entry -> (String, Data) in
                if entry.directory { return (entry.path, Data()) }
                guard let digest = entry.digest else { throw Failure.invalidJournal }
                return (entry.path, digest)
            })
            _ = try create(source: source, target: URL(fileURLWithPath: forward.source), journalParent: stage, move: true,
                           selectedSource: verifiedReverseSource(), verifiedSourceInventory: inventory, check: check,
                           expectedPlanningVolumes: .init(source: forward.targetVolume, target: forward.sourceVolume),
                           operationID: entryID)
            guard try inspectRenameReversal(reverse, forward: forward) != nil else { throw Failure.invalidJournal }
        } else if (try? renameUndoCompleted(stage, entryID: entryID, check: check)) == true {
            return true
        }
        _ = try verifiedReverseSource()
        let outcome = try resume(reverse, control: {
            do { try check(); return .proceed } catch { return .pause }
        }, fault: { checkpoint in
            if checkpoint == .willRetainSource { _ = try verifiedReverseSource() }
        })
        guard outcome == .completed else { throw CocoaError(.userCancelled) }
        guard try renameUndoCompleted(stage, entryID: entryID, check: check) else { throw Failure.changedTarget }
        return true
    }

    private struct PlannedEntry: Codable, Equatable {
        let path: String
        let directory: Bool
        let size: Int64
        let digest: Data?
        let symbolicLink: Data?
        var metadata: Metadata?
        init(_ entry: Entry) {
            path = entry.path; directory = entry.directory; size = entry.size
            digest = entry.digest; symbolicLink = entry.symbolicLink; metadata = entry.metadata
        }
    }
    private struct CopyPlan: Codable {
        let id: String, source: String, target: String
        let entries: [PlannedEntry]
        let previous: Data?
        let smbReplacementAlias: String?
        let previousMetadata: Data?
        let previousNFSModified: NFSModification?
        let move: Bool
        let sourceVolume: String?, targetVolume: String?
        let privateExFATJournalParent: String?
        let nfsSourceRetention: Bool?
        let ntfsSourceRetention: Bool?
        let creationProofKey: Data?
    }
    private static func encodeProof<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        return Data(SHA256.hash(data: try encoder.encode(value)))
    }
    static func planFingerprint(_ stage: URL) throws -> Data {
        try planFingerprint(readJournal(stage))
    }
    private static func planFingerprint(_ journal: Journal) throws -> Data {
        try encodeProof(CopyPlan(id: journal.id, source: journal.source, target: journal.target,
            entries: journal.entries.map(PlannedEntry.init), previous: journal.previousProof,
            smbReplacementAlias: journal.smbReplacementAlias, previousMetadata: journal.previousMetadataProof,
            previousNFSModified: journal.previousNFSModified, move: journal.move == true,
            sourceVolume: journal.sourceVolume, targetVolume: journal.targetVolume,
            privateExFATJournalParent: journal.privateExFATJournalParent, nfsSourceRetention: journal.nfsSourceRetention,
            ntfsSourceRetention: journal.ntfsSourceRetention,
            creationProofKey: journal.creationProofKey))
    }
    private static func plannedEntries(_ source: URL, checkCancellation: () throws -> Void = {},
                                       rootModified: NFSModification? = nil) throws -> [PlannedEntry] {
        var entries: [PlannedEntry] = []
        func visit(_ url: URL, _ relative: String) throws {
            try checkCancellation()
            guard entries.count < 100_000 else { throw Failure.unsupported }
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw ioFailure(.changedSource) }
            let folder = info.st_mode & S_IFMT == S_IFDIR
            guard folder || info.st_mode & S_IFMT == S_IFREG else { throw Failure.unsupported }
            entries.append(PlannedEntry(Entry(path: relative, directory: folder, size: folder ? 0 : info.st_size,
                digest: folder ? nil : try sourceDigest(url, check: checkCancellation),
                metadata: try captureMetadata(url, verifiedModified: relative.isEmpty ? rootModified : nil).value)))
            if folder {
                for child in try NativeDirectoryContents.children(of: url, check: checkCancellation).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    try visit(child, relative.isEmpty ? child.lastPathComponent : relative + "/" + child.lastPathComponent)
                }
            }
        }
        try visit(source, ""); return entries
    }
    /// Includes bytes and portable metadata, without unstable server inode IDs
    /// or internal ownership/replace-lock attributes. A private backup rename
    /// therefore retains the same approved previous-version fingerprint.
    static func rootFingerprint(_ url: URL, checkCancellation: () throws -> Void = {}) throws -> Data {
        try encodeProof(plannedEntries(url, checkCancellation: checkCancellation))
    }
    private static func replacementProof(_ entries: [PlannedEntry], provenance: Data?) throws -> Data {
        guard let provenance else { return try encodeProof(entries) }
        var entries = entries
        guard !entries.isEmpty, entries[0].metadata?.attributes.removeValue(forKey: provenanceAttribute) == provenance else {
            throw Failure.changedTarget
        }
        return try encodeProof(entries)
    }
    private static func replacementFingerprint(_ url: URL, journal: Journal,
                                               checkCancellation: () throws -> Void = {}) throws -> Data {
        try replacementProof(plannedEntries(url, checkCancellation: checkCancellation),
                             provenance: journal.previousNFSClaimProvenance)
    }
    private static func verifiedClaimProvenance(_ target: URL, descriptor: Int32, journal: Journal,
                                                checkCancellation: () throws -> Void = {}) throws -> Data? {
        var opened = stat(), named = stat()
        guard fstat(descriptor, &opened) == 0, opened.st_dev == journal.device else { throw Failure.changedTarget }
        let entries = try plannedEntries(target, checkCancellation: checkCancellation)
        var bytes = [UInt8](repeating: 0, count: 128)
        let count = fgetxattr(descriptor, replaceClaim, &bytes, bytes.count, 0, 0)
        let token = Data(journal.id.utf8)
        guard count == token.count, Data(bytes.prefix(count)) == token,
              lstat(target.path, &named) == 0, named.st_dev == opened.st_dev, named.st_ino == opened.st_ino,
              named.st_ctimespec.tv_sec == opened.st_ctimespec.tv_sec,
              named.st_ctimespec.tv_nsec == opened.st_ctimespec.tv_nsec else { throw Failure.changedTarget }
        let recorded = journal.previousNFSClaimProvenance
        if try replacementProof(entries, provenance: recorded) == journal.previousMetadataProof { return recorded }
        // Darwin creates an AppleDouble file on the first NFS xattr write and
        // can add provenance along with our claim. Removing that exact value
        // from the proof must recover the entire pre-claim inventory.
        guard recorded == nil, journal.previousNFSModified != nil, journal.privateExFATJournalParent != nil,
              let observed = entries.first?.metadata?.attributes[provenanceAttribute], (1...64).contains(observed.count),
              try replacementProof(entries, provenance: observed) == journal.previousMetadataProof else {
            throw Failure.changedTarget
        }
        return observed
    }
    static func verifyReplacementBackup(_ backup: URL, stage: URL, plan: Data, expected: Data,
                                        checkCancellation: () throws -> Void) throws {
        let journal = try readJournal(stage)
        guard journal.backupReady == true, journal.previousMetadataProof == expected,
              replacementBackup(journal, stage: stage).path == backup.path, try planFingerprint(journal) == plan,
              try replacementFingerprint(backup, journal: journal, checkCancellation: checkCancellation) == expected else {
            throw Failure.changedTarget
        }
    }
    static func entryFingerprint(_ entries: [Entry]) throws -> Data {
        try encodeProof(entries.map(PlannedEntry.init))
    }
    /// rclone's NFS directory rename can change the root mtime. Restore it
    /// only while adopting our claimed private backup and only if substituting
    /// that single value accounts for the entire difference from the plan.
    private static func verifyRetainedNFSReplacement(_ backup: URL, journal: Journal) throws {
        guard let modified = journal.previousNFSModified,
              let expected = journal.previousMetadataProof else { throw Failure.changedTarget }
        try verifyRetainedNFSItem(backup, modified: modified, expected: expected,
                                  device: journal.device, failure: .changedTarget,
                                  provenance: journal.previousNFSClaimProvenance) { fd in
            let token = Data(journal.id.utf8)
            var bytes = [UInt8](repeating: 0, count: 128)
            let count = fgetxattr(fd, replaceClaim, &bytes, bytes.count, 0, 0)
            guard count == token.count, Data(bytes.prefix(max(0, count))) == token else { throw Failure.changedTarget }
        }
    }
    private static func verifyRetainedNFSSource(_ journal: Journal) throws {
        guard journal.state == .moving, let metadata = journal.entries.first?.metadata else { throw Failure.changedSource }
        let sourceParent = URL(fileURLWithPath: journal.source).deletingLastPathComponent()
        let expected = try encodeProof(journal.entries.map(PlannedEntry.init))
        let modified = NFSModification(seconds: metadata.modified, nanoseconds: metadata.modifiedNanos)
        try verifyRetainedNFSItem(quarantine(journal), modified: modified, expected: expected,
                                  device: directory(sourceParent).st_dev, failure: .changedSource) { _ in
            try verifyRetainedNFSSidecar(journal)
        }
    }
    private static func verifyRetainedNFSItem(_ item: URL, modified: NFSModification, expected: Data,
                                             device: Int32, failure: Failure,
                                             provenance: Data? = nil,
                                             verifyOwnership: (Int32) throws -> Void) throws {
        guard (0..<1_000_000_000).contains(modified.nanoseconds) else { throw failure }
        let fd = open(item.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw ioFailure(failure) }
        defer { close(fd) }
        var initial = stat(), current = stat()
        guard fstat(fd, &initial) == 0, initial.st_dev == device else { throw failure }
        try verifyOwnership(fd)
        func sameEntry() -> Bool {
            lstat(item.path, &current) == 0 && current.st_dev == initial.st_dev && current.st_ino == initial.st_ino &&
                current.st_ctimespec.tv_sec == initial.st_ctimespec.tv_sec &&
                current.st_ctimespec.tv_nsec == initial.st_ctimespec.tv_nsec
        }
        if try replacementProof(plannedEntries(item), provenance: provenance) == expected {
            guard sameEntry() else { throw failure }
            return
        }
        guard initial.st_mode & S_IFMT == S_IFDIR,
              try replacementProof(plannedEntries(item, rootModified: modified), provenance: provenance) == expected,
              sameEntry() else { throw failure }
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = UInt32(ATTR_CMN_MODTIME)
        var time = modified.value
        guard fsetattrlist(fd, &attributes, &time, MemoryLayout<timespec>.size, 0) == 0 else { throw ioFailure(failure) }
        try synchronize(fd)
        guard try replacementProof(plannedEntries(item), provenance: provenance) == expected else { throw failure }
    }
    static func matchesInitialCopy(_ stage: URL, source: URL, target: URL, previousFingerprint: Data?,
                                   checkCancellation: () throws -> Void = {}) throws -> Bool {
        try checkCancellation()
        let journal = try readJournal(stage)
        guard journal.version == 2, journal.source == source.path, journal.target == target.path,
              journal.move != true, journal.state == .ready, journal.backupReady != true,
              journal.entries.allSatisfy({ !$0.owned && $0.offset == 0 && !$0.complete && $0.metadataApplied != true }),
              journal.entries.map(PlannedEntry.init) == (try plannedEntries(source, checkCancellation: checkCancellation)) else { return false }
        let previous = SafeFileOperations.exists(target) ? try rootFingerprint(target, checkCancellation: checkCancellation) : nil
        let previousContent = previous == nil ? nil : try proof(target, check: checkCancellation)
        return previous == previousFingerprint && previousContent == journal.previousProof
    }
    private static func plannedChildren(_ entries: [Entry], sourceNames: Bool = false) -> [String: Set<String>] {
        var children: [String: Set<String>] = [:]
        for entry in entries where !entry.path.isEmpty {
            let path = (sourceNames ? entry.sourcePath : entry.path) as NSString
            children[path.deletingLastPathComponent, default: []].insert(path.lastPathComponent)
        }
        return children
    }

    private static func matchesChildren(of fd: Int32, expected: Set<String>,
                                        checkCancellation: () throws -> Void = {}) throws -> Bool {
        // Use the verified directory handle and read names only. Path-based
        // Foundation enumeration can reopen a different directory on SMB.
        let duplicate = fcntl(fd, F_DUPFD_CLOEXEC, 0)
        guard duplicate >= 0 else { throw ioFailure(.changedTarget) }
        guard let entries = fdopendir(duplicate) else {
            let error = ioFailure(.changedTarget)
            close(duplicate)
            throw error
        }
        defer { closedir(entries) }
        var remaining = expected
        while true {
            try checkCancellation()
            errno = 0
            guard let row = readdir(entries) else {
                if errno == EINTR { continue }
                if errno != 0 { throw ioFailure(.changedTarget) }
                return remaining.isEmpty
            }
            let name = withUnsafePointer(to: &row.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(validatingUTF8: $0) }
            }
            guard let name else { return false }
            if name == "." || name == ".." { continue }
            guard remaining.remove(name) != nil else { return false }
        }
    }

    private static func verifyTargetChildren(_ url: URL, fd: Int32, expected: Set<String>, smb: Bool,
                                             checkCancellation: () throws -> Void) throws {
        let matches: Bool
        if smb {
            matches = Set(try NativeDirectoryContents.names(in: fd, excludingSMBCompanions: true,
                                                           check: checkCancellation)) == expected
        } else {
            var volume = statfs()
            guard fstatfs(fd, &volume) == 0 else { throw ioFailure(.changedTarget) }
            if NativeDirectoryContents.usesRawNames(volume) {
                matches = Set(try NativeDirectoryContents.names(in: fd, check: checkCancellation)) == expected
            } else {
                matches = Set(try FileManager.default.contentsOfDirectory(atPath: url.path)) == expected
            }
        }
        guard matches else { throw Failure.changedTarget }
    }

    static func verifyCompletedCopy(_ journal: Journal, stage: URL, previousFingerprint: Data?, moving: Bool = false,
                                            checkCancellation: () throws -> Void = {},
                                            progress: (Int64, Int64, TransferDirectoryCheck?) -> Void = { _, _, _ in },
                                            retrySMBReadback: Bool = false,
                                            targetReadbackFailure: (String) -> Void = { _ in },
                                            retainedNTFSTarget: URL? = nil, bindNTFSInodes: Bool = false) throws {
        try checkCancellation()
        // A private rename can commit just before the process exits.
        // Its durable intent, private owner and contents prove the move even
        // if the final journal state was never written. Verification below
        // still checks both the entire target and the retained source.
        if journal.state != .completed {
            guard moving, journal.state == .moving,
                  journal.ntfsSourceRetention == true || journal.supportsSameDirectoryRename,
                  journal.quarantineCreated == true, journal.moveProof != nil else {
                throw Failure.changedTarget
            }
            if journal.ntfsSourceRetention != true {
                let recovery = quarantine(journal).deletingLastPathComponent()
                guard privateDirectory(try directory(recovery), at: recovery) else { throw Failure.changedSource }
            }
            try verifyMoveRecovery(journal)
        }
        guard journal.version == 2, (journal.move == true) == moving,
              (journal.previousProof != nil) == (previousFingerprint != nil),
              journal.entries.allSatisfy({ $0.owned && $0.complete && $0.offset == $0.size && $0.metadataApplied == true && $0.metadata != nil }) else { throw Failure.changedTarget }
        let published = URL(fileURLWithPath: journal.target), parent = published.deletingLastPathComponent()
        let target = retainedNTFSTarget ?? published
        if bindNTFSInodes || retainedNTFSTarget != nil {
            guard isFSKitNTFS(parent), journal.targetVolume?.hasPrefix("ntfs:") == true else {
                throw Failure.changedTarget
            }
        }
        if journal.privateExFATJournalParent != nil {
            _ = try verifiedTarget(journal)
        }
        if let expected = journal.targetVolume { guard try volume(parent, matching: expected) == expected else { throw Failure.changedTarget } }
        let device = try directory(parent).st_dev
        let smbTarget = isSMB(parent)
        let children = plannedChildren(journal.entries)
        let total = Int64(journal.entries.count) * (moving ? 2 : 1) + (previousFingerprint == nil ? 0 : 1)
        var done: Int64 = 0
        progress(done, total, nil)
        func openPublication(_ url: URL, entry: Entry, readbackFailure: (String) -> Void) throws -> Int32 {
            let fd = try openOwnedTarget(url, entry: entry, device: device, token: Data(journal.id.utf8),
                                         targetReadbackFailure: readbackFailure)
            guard bindNTFSInodes || retainedNTFSTarget != nil else { return fd }
            do {
                var info = stat()
                guard fstat(fd, &info) == 0, entry.ownedInode == info.st_ino else { throw Failure.changedTarget }
                return fd
            } catch {
                close(fd)
                throw error
            }
        }
        var rootInode: ino_t?
        if let root = journal.entries.first, root.path.isEmpty, root.directory {
            // Prove the published root before opening any descendant payload.
            let fd = try openPublication(target, entry: root, readbackFailure: targetReadbackFailure)
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw ioFailure(.changedTarget) }
            rootInode = info.st_ino
        }
        func verifyPublishedEntry(_ entry: Entry, forceFreshRead: Bool = false,
                                  checkOpened: (stat) throws -> Void = { _ in },
                                  readbackFailure: (String) -> Void) throws {
            try checkCancellation()
            if entry.directory { progress(done, total, .init(side: .destination, relativePath: entry.path)) }
            let url = entry.path.isEmpty ? target : target.appendingPathComponent(entry.path, isDirectory: entry.directory)
            let fd = try openPublication(url, entry: entry, readbackFailure: readbackFailure)
            defer { close(fd) }
            var opened = stat()
            guard fstat(fd, &opened) == 0 else { throw ioFailure(.changedTarget) }
            try checkOpened(opened)
            if entry.path.isEmpty, let rootInode, opened.st_ino != rootInode { throw Failure.changedTarget }
            if entry.directory {
                let names = children[entry.path] ?? []
                try verifyTargetChildren(url, fd: fd, expected: names, smb: smbTarget, checkCancellation: checkCancellation)
            } else {
                if forceFreshRead { try disableDataCache(fd) }
                else { _ = try useUncachedSMBPayload(fd, size: entry.size, smb: smbTarget) }
                guard try targetContentsMatch(fd, entry: entry, mountedPath: url, check: checkCancellation) else {
                    readbackFailure(entry.path)
                    throw Failure.changedTarget
                }
            }
            // Bind the metadata read and the final public pathname to the handle
            // used for the content check. These inode numbers are never persisted.
            func matchesOpened(_ info: stat) -> Bool {
                info.st_dev == opened.st_dev && info.st_ino == opened.st_ino &&
                    info.st_mode & S_IFMT == opened.st_mode & S_IFMT &&
                    (entry.directory || (info.st_size == opened.st_size && info.st_nlink == 1))
            }
            func verifyReadVersion(_ info: stat) throws {
                guard !entry.directory else { return }
                guard info.st_mtimespec.tv_sec == opened.st_mtimespec.tv_sec,
                      info.st_mtimespec.tv_nsec == opened.st_mtimespec.tv_nsec,
                      info.st_ctimespec.tv_sec == opened.st_ctimespec.tv_sec,
                      info.st_ctimespec.tv_nsec == opened.st_ctimespec.tv_nsec else {
                    readbackFailure(entry.path)
                    throw Failure.changedTarget
                }
            }
            guard let metadata = entry.targetMetadata else { throw Failure.changedTarget }
            let metadataMatches: Bool
            if let digest = entry.linkCompanionDigest {
                metadataMatches = try verifyNTFSLinkMetadata(metadata, digest: digest, at: url, opened: fd, device: device)
            } else {
                metadataMatches = try verifyMetadata(metadata, at: url, symbolicLink: entry.symbolicLink != nil, checkCancellation: checkCancellation, inspect: { metadataFD in
                      var info = stat()
                      guard fstat(metadataFD, &info) == 0 else { throw ioFailure(.changedTarget) }
                      guard matchesOpened(info) else { throw Failure.changedTarget }
                      try verifyReadVersion(info)
                })
            }
            guard metadataMatches else { throw Failure.changedTarget }
            if smbTarget, !entry.directory, forceFreshRead ||
                (opened.st_ctimespec.tv_sec == opened.st_mtimespec.tv_sec &&
                 opened.st_ctimespec.tv_nsec == opened.st_mtimespec.tv_nsec) {
                // Some SMB servers report the write time as the change time.
                // An independent writer can alter bytes and restore that one
                // timestamp while the metadata check still sees our inode.
                let fresh = try openOwnedTarget(url, entry: entry, device: device, token: Data(journal.id.utf8),
                                                targetReadbackFailure: readbackFailure)
                defer { close(fresh) }
                var refreshed = stat()
                guard fstat(fresh, &refreshed) == 0 else { throw ioFailure(.changedTarget) }
                guard matchesOpened(refreshed) else { throw Failure.changedTarget }
                try verifyReadVersion(refreshed)
                try disableDataCache(fresh)
                guard try targetContentsMatch(fresh, entry: entry, check: checkCancellation) else {
                    readbackFailure(entry.path)
                    throw Failure.changedTarget
                }
            }
            var current = stat()
            guard lstat(url.path, &current) == 0 else { throw ioFailure(.changedTarget) }
            guard matchesOpened(current) else { throw Failure.changedTarget }
            try verifyReadVersion(current)
            done += 1; progress(done, total, nil)
        }
        for entry in journal.entries where !entry.directory {
            guard retrySMBReadback, smbTarget, !moving, previousFingerprint == nil else {
                try verifyPublishedEntry(entry, readbackFailure: targetReadbackFailure)
                continue
            }
            var readbackFailed = false
            var initial: stat?
            do {
                try verifyPublishedEntry(entry, checkOpened: { initial = $0 }, readbackFailure: { _ in readbackFailed = true })
            } catch Failure.changedTarget where readbackFailed && initial != nil {
                // A fresh handle can resolve a transient SMB read or stat
                // discrepancy. Require both uncached reads and the complete
                // ownership and metadata proof before issuing a receipt.
                try checkCancellation()
                do {
                    try verifyPublishedEntry(entry, forceFreshRead: true, checkOpened: { retry in
                        guard let initial, retry.st_dev == initial.st_dev, retry.st_ino == initial.st_ino,
                              retry.st_birthtimespec.tv_sec == initial.st_birthtimespec.tv_sec,
                              retry.st_birthtimespec.tv_nsec == initial.st_birthtimespec.tv_nsec else {
                            throw Failure.changedTarget
                        }
                    }, readbackFailure: { _ in })
                } catch {
                    targetReadbackFailure(entry.path)
                    throw error
                }
            } catch {
                if readbackFailed { targetReadbackFailure(entry.path) }
                throw error
            }
        }
        if let previous = previousFingerprint {
            let backup = replacementBackup(journal, stage: stage)
            if journal.privateExFATJournalParent != nil {
                close(try openTargetRecovery(journal, create: false))
            }
            guard journal.backupReady == true, try proof(backup, check: checkCancellation) == journal.previousProof,
                  try replacementFingerprint(backup, journal: journal, checkCancellation: checkCancellation) == previous else {
                throw Failure.changedTarget
            }
            if let savedMetadata = journal.previousMetadataProof { guard savedMetadata == previous else { throw Failure.changedTarget } }
            done += 1; progress(done, total, nil)
        }
        if moving {
            let original = quarantine(journal)
            try verifyMoveRecovery(journal)
            guard journal.quarantineCreated == true, let expected = journal.moveProof,
                  try proof(original, check: checkCancellation) == expected else { throw Failure.changedSource }
            if let expected = journal.sourceVolume {
                guard try volume(URL(fileURLWithPath: journal.source).deletingLastPathComponent(), matching: expected) == expected else { throw Failure.changedSource }
            }
            for entry in journal.entries {
                try checkCancellation()
                let item = entry.path.isEmpty ? original : original.appendingPathComponent(entry.path, isDirectory: entry.directory)
                guard let metadata = entry.metadata,
                      try verifyMetadata(metadata, at: item, checkCancellation: checkCancellation) else { throw Failure.changedSource }
                done += 1; progress(done, total, nil)
            }
        }
        // Inventory directories after payload and recovery checks. Checking a
        // parent first leaves its inventory unverified throughout those reads.
        for entry in journal.entries.reversed() where entry.directory {
            try verifyPublishedEntry(entry, readbackFailure: targetReadbackFailure)
        }
        try checkCancellation()
    }
    private static func openOwnedTarget(_ url: URL, entry: Entry, device: dev_t, token: Data,
                                        targetReadbackFailure: (String) -> Void) throws -> Int32 {
        // A replacement FIFO must fail verification even when no writer is connected.
        let fd = open(url.path, O_RDONLY | entry.noFollowOpenFlag | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw ioFailure(.changedTarget) }
        do {
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw ioFailure(.changedTarget) }
            guard info.st_dev == device, info.st_mode & S_IFMT == entry.kind,
                  entry.symbolicLink == nil || entry.ownedInode == info.st_ino,
                  entry.directory || info.st_nlink == 1 else { throw Failure.changedTarget }
            try verifyTargetOwner(fd, at: url, entry: entry, token: token, targetReadbackFailure: targetReadbackFailure)
            return fd
        } catch {
            close(fd)
            throw error
        }
    }
    static func verifyCopyOwnership(_ stage: URL, target: URL, plan: Data, previousFingerprint: Data?) throws {
        let journal = try readJournal(stage)
        guard plan.count == 32, target.path == journal.target,
              stage.deletingLastPathComponent().path == target.deletingLastPathComponent().path,
              try planFingerprint(journal) == plan, try observedDatesFingerprint(journal) == nil else { throw Failure.changedTarget }
        try verifyCompletedCopy(journal, stage: stage, previousFingerprint: previousFingerprint)
    }
    private static func observedDatesFingerprint(_ journal: Journal) throws -> Data? {
        let dates = journal.entries.map(\.observedTargetDates)
        return dates.contains(where: { $0 != nil }) ? try encodeProof(dates) : nil
    }
    static func verifyPublicationOwnership(_ stage: URL, target: URL, plan: Data, previousFingerprint: Data?, moving: Bool,
                                           observedDates: Data? = nil,
                                           checkCancellation: () throws -> Void = {},
                                           progress: (Int64, Int64, TransferDirectoryCheck?) -> Void = { _, _, _ in },
                                           retrySMBReadback: Bool = false,
                                           targetReadbackFailure: (String) -> Void = { _ in },
                                           retainedNTFSTarget: URL? = nil, bindNTFSInodes: Bool = false) throws {
        try checkCancellation()
        let journal = try readJournal(stage)
        guard plan.count == 32, target.path == journal.target,
              journal.privateExFATJournalParent != nil ||
                stage.deletingLastPathComponent().path == target.deletingLastPathComponent().path,
              try planFingerprint(journal) == plan, try observedDatesFingerprint(journal) == observedDates else { throw Failure.changedTarget }
        if let retainedNTFSTarget {
            let retainedParent = retainedNTFSTarget.deletingLastPathComponent()
            let prefix = ".OpenCommanderMoved-"
            let name = retainedParent.lastPathComponent
            guard name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
                  retainedParent.deletingLastPathComponent().path == target.deletingLastPathComponent().path,
                  retainedNTFSTarget.lastPathComponent == target.lastPathComponent else { throw Failure.changedTarget }
        }
        try verifyCompletedCopy(journal, stage: stage, previousFingerprint: previousFingerprint, moving: moving,
                                checkCancellation: checkCancellation, progress: progress, retrySMBReadback: retrySMBReadback,
                                targetReadbackFailure: targetReadbackFailure, retainedNTFSTarget: retainedNTFSTarget,
                                bindNTFSInodes: bindNTFSInodes)
    }
    static func verifiedNTFSSourceRestoration(_ stage: URL, retained: URL, target: URL,
                                              check: () throws -> Void) throws -> FileUndoRecord.ExclusivePublication {
        let journal = try readJournal(stage)
        guard journal.state == .completed, journal.move != true, journal.previousProof == nil,
              stage.deletingLastPathComponent().path == target.deletingLastPathComponent().path,
              journal.source == retained.path, journal.target == target.path,
              journal.sourceVolume == journal.targetVolume,
              journal.targetVolume?.hasPrefix("ntfs:") == true else { throw Failure.changedTarget }
        let proof = FileUndoRecord.ExclusivePublication(stage: stage, plan: try planFingerprint(journal), previous: nil,
            observedDates: try observedDatesFingerprint(journal))
        try verifyPublicationOwnership(stage, target: target, plan: proof.plan, previousFingerprint: nil, moving: false,
                                       observedDates: proof.observedDates, checkCancellation: check, bindNTFSInodes: true)
        return proof
    }

    /// Queue completion binds both publication and the retained versions, using
    /// the original portable metadata proof rather than a later backup baseline.
    static func verifiedUndo(_ stage: URL, checkCancellation: () throws -> Void = {},
                             activity: (DurableFileCopy.Activity) -> Void = { _ in },
                             targetReadbackFailure: (String) -> Void = { _ in }) throws -> FileUndoRecord {
        try checkCancellation()
        let journal = try readJournal(stage)
        let previous: Data?
        if journal.previousProof != nil {
            guard let saved = journal.previousMetadataProof else { throw Failure.changedTarget }
            previous = saved
        } else { previous = nil }
        let moving = journal.move == true
        let checksRetainedVersions = previous != nil || moving
        // Check retained versions before reading them to build the receipt.
        // A plain copy has no such versions; the journal-backed receipt
        // verifies the complete publication below.
        if checksRetainedVersions {
            try verifyCompletedCopy(journal, stage: stage, previousFingerprint: previous, moving: moving,
                                    checkCancellation: checkCancellation, progress: { done, total, directory in
                activity(.init(phase: .verifying, done: done, total: total * 2 + 1, countsEntries: true, checksReceipt: true,
                               directoryCheck: directory))
            }, targetReadbackFailure: targetReadbackFailure)
        }
        let record = FileUndoRecord(source: URL(fileURLWithPath: journal.source), destination: URL(fileURLWithPath: journal.target),
            replacedBackup: previous == nil ? nil : replacementBackup(journal, stage: stage),
            quarantinedSource: moving ? quarantine(journal) : nil,
            exclusivePublication: .init(stage: stage, plan: try planFingerprint(journal), previous: previous, moving: moving,
                                        observedDates: try observedDatesFingerprint(journal),
                                        payloadFlushUnconfirmed: journal.payloadFlushUnconfirmed),
            checkSnapshotCancellation: checkCancellation)
        var receiptTotal: Int64 = 0
        try record.verifyUnchangedDestination(checkCancellation: checkCancellation, publicationProgress: { done, total, directory in
            let prior = checksRetainedVersions ? total : 0
            receiptTotal = prior + total + (checksRetainedVersions ? 1 : 0)
            activity(.init(phase: .verifying, done: prior + done, total: receiptTotal, countsEntries: true, checksReceipt: true,
                           directoryCheck: directory))
        }, retrySMBReadback: !checksRetainedVersions, publicationReadbackFailure: targetReadbackFailure)
        try record.verifyRecovery(checkCancellation: checkCancellation)
        try checkCancellation()
        if checksRetainedVersions {
            activity(.init(phase: .verifying, done: receiptTotal, total: receiptTotal, countsEntries: true, checksReceipt: true))
        }
        return record
    }
    static func verifiedCopyUndo(_ stage: URL, previousFingerprint: Data?, displaySource: String) throws -> FileUndoRecord {
        let journal = try readJournal(stage)
        if previousFingerprint != nil {
            try verifyCompletedCopy(journal, stage: stage, previousFingerprint: previousFingerprint)
        }
        let record = FileUndoRecord(source: URL(fileURLWithPath: journal.source), destination: URL(fileURLWithPath: journal.target),
            replacedBackup: journal.previousProof == nil ? nil : replacementBackup(journal, stage: stage),
            exclusivePublication: .init(stage: stage, plan: try planFingerprint(journal), previous: previousFingerprint,
                                        observedDates: try observedDatesFingerprint(journal),
                                        payloadFlushUnconfirmed: journal.payloadFlushUnconfirmed))
        record.displaySource = displaySource
        try record.verifyUnchangedDestination(); try record.verifyRecovery(); return record
    }
    /// The immutable inventory can contain100,000 metadata-rich entries. A
    /// complete rewrite per MiB or per entry is quadratic and sends the whole
    /// inventory back over SMB. Append only bounded mutable deltas instead.
    /// Target bytes are still flushed before their durable progress record.
    private final class ProgressLog {
        private struct EntryState: Codable {
            let owned: Bool
            let offset: Int64
            let complete: Bool
            let metadataApplied: Bool?
            let observedTargetDates: TargetDates?
            let targetProvenance: Data?
            let targetMACL: Data?
            let ownedInode: UInt64?
            let cancelRetired: Bool?
            let linkCompanionDigest: Data?
            init(_ value: Entry) {
                owned = value.owned; offset = value.offset
                complete = value.complete; metadataApplied = value.metadataApplied
                observedTargetDates = value.observedTargetDates
                targetProvenance = value.targetProvenance
                targetMACL = value.targetMACL
                ownedInode = value.ownedInode
                cancelRetired = value.cancelRetired
                linkCompanionDigest = value.linkCompanionDigest
            }
        }
        private struct Delta: Codable {
            let sequence: Int
            let state: State
            let device: Int32
            let backupReady: Bool?
            let moveProof: Data?
            let moveSidecarProof: Data?
            let quarantineCreated: Bool?
            let cancelCleanupDone: Bool?
            let cancelRestore: CancelRestore?
            let payloadFlushUnconfirmed: Bool?
            let previousNFSClaimProvenance: Data?
            let index: Int?
            let entry: EntryState?
            let restoredDigest: Data?
            let rewoundCheckpoint: Bool?

            init(_ journal: Journal, sequence: Int, index: Int?, restoredDigest: Data?, rewoundCheckpoint: Bool) {
                self.sequence = sequence; self.index = index
                state = journal.state; device = journal.device
                backupReady = journal.backupReady; moveProof = journal.moveProof
                moveSidecarProof = journal.moveSidecarProof
                quarantineCreated = journal.quarantineCreated
                cancelCleanupDone = journal.cancelCleanupDone
                cancelRestore = journal.cancelRestore
                payloadFlushUnconfirmed = journal.payloadFlushUnconfirmed
                previousNFSClaimProvenance = journal.previousNFSClaimProvenance
                self.restoredDigest = restoredDigest
                self.rewoundCheckpoint = rewoundCheckpoint ? true : nil
                // Old decoders reject this index without an EntryState. They
                // must never resume the obsolete digest after a downgrade.
                entry = restoredDigest == nil ? index.map { EntryState(journal.entries[$0]) } : nil
            }
            func apply(to journal: inout Journal) throws {
                guard rewoundCheckpoint != true || (index != nil && entry != nil && restoredDigest == nil) else {
                    throw Failure.invalidJournal
                }
                if let restoredDigest {
                    guard let index, entry == nil, journal.entries.indices.contains(index),
                          journal.isSameShareSMBRestore, journal.entries[index].canRepairUnwrittenDigest,
                          journal.entries[index].digest != restoredDigest, restoredDigest.count == 32,
                          state == journal.state, state == .copying || state == .paused else { throw Failure.invalidJournal }
                    journal.entries[index].digest = restoredDigest
                } else {
                    guard (index == nil) == (entry == nil) else { throw Failure.invalidJournal }
                }
                guard moveProof == nil || moveProof?.count == 32,
                      moveProof == nil || journal.move == true,
                      moveSidecarProof == nil || (moveSidecarProof?.count == 32 && moveProof != nil && journal.retainsLoopbackNFSSource),
                      journal.moveSidecarProof == nil || journal.moveSidecarProof == moveSidecarProof,
                      quarantineCreated != true || journal.move == true,
                      backupReady != true || journal.previousProof != nil,
                      journal.backupReady != true || backupReady == true,
                      journal.quarantineCreated != true || quarantineCreated == true,
                      journal.cancelCleanupDone != true || cancelCleanupDone == true,
                      cancelCleanupDone != true || state == .cancelled,
                      cancelRestore == nil || (state == .cancelled && journal.previousProof != nil && cancelRestore?.plan.count == 32),
                      journal.cancelRestore == nil || journal.cancelRestore == cancelRestore,
                      journal.payloadFlushUnconfirmed != true || payloadFlushUnconfirmed == true,
                      payloadFlushUnconfirmed != true || journal.permitsUnconfirmedPayloadFlush,
                      journal.previousNFSClaimProvenance == nil || journal.previousNFSClaimProvenance == previousNFSClaimProvenance,
                      previousNFSClaimProvenance == nil || (journal.previousNFSModified != nil &&
                          journal.privateExFATJournalParent != nil && (1...64).contains(previousNFSClaimProvenance?.count ?? 0) &&
                          (journal.previousNFSClaimProvenance != nil || state == .backingUp)),
                      journal.moveProof == nil || journal.moveProof == moveProof else { throw Failure.invalidJournal }
                if let index, let entry {
                    guard journal.entries.indices.contains(index) else { throw Failure.invalidJournal }
                    let old = journal.entries[index]
                    if rewoundCheckpoint == true {
                        guard journal.targetVolume?.hasPrefix("smb:") == true, journal.creationProofKey != nil,
                              state == journal.state, state == .paused || state == .copying,
                              old.owned, !old.directory, !old.complete, !entry.complete, entry.offset < old.offset,
                              old.ownedInode != nil, entry.ownedInode == old.ownedInode else { throw Failure.invalidJournal }
                    }
                    guard (entry.offset >= old.offset || rewoundCheckpoint == true),
                          (0...old.size).contains(entry.offset),
                          entry.offset == 0 || entry.owned,
                          !old.owned || entry.owned, !old.complete || entry.complete,
                          entry.ownedInode == nil || entry.owned,
                          old.ownedInode == nil || old.ownedInode == entry.ownedInode,
                          entry.cancelRetired != true || (state == .cancelled && entry.ownedInode != nil),
                          old.cancelRetired != true || entry.cancelRetired == true,
                          old.linkCompanionDigest == nil || old.linkCompanionDigest == entry.linkCompanionDigest,
                          entry.linkCompanionDigest == nil || (entry.linkCompanionDigest?.count == 32 &&
                              old.symbolicLink != nil && entry.owned && entry.complete &&
                              journal.targetVolume?.hasPrefix("ntfs:") == true),
                          old.metadataApplied != true || entry.metadataApplied == true,
                          old.metadataApplied != true || old.targetProvenance == entry.targetProvenance,
                          entry.targetProvenance == nil || (entry.metadataApplied == true &&
                              (1...64).contains(entry.targetProvenance?.count ?? 0) &&
                              old.metadata?.attributes[provenanceAttribute] == nil &&
                              ((journal.localLabelCandidate && entry.owned) || (journal.directTreeClaims == true &&
                              journal.move != true && journal.previousProof == nil && journal.targetVolume?.hasPrefix("ntfs:") == true))),
                          old.metadataApplied != true || old.targetMACL == entry.targetMACL,
                          entry.targetMACL == nil || (journal.localLabelCandidate && entry.owned && entry.metadataApplied == true &&
                              (1...1024).contains(entry.targetMACL?.count ?? 0) && old.metadata?.attributes[maclAttribute] == nil),
                          old.metadataApplied != true || old.observedTargetDates == entry.observedTargetDates,
                          entry.observedTargetDates == nil ||
                            (entry.metadataApplied == true && entry.observedTargetDates?.isValid == true &&
                             journal.move != true && journal.previousProof == nil &&
                             (isNFSVolumeToken(journal.targetVolume) || journal.targetVolume?.hasPrefix("smb:") == true)),
                          (!entry.complete || (entry.owned && entry.offset == old.size)),
                          entry.metadataApplied != true || entry.complete else { throw Failure.invalidJournal }
                    journal.entries[index].owned = entry.owned
                    journal.entries[index].offset = entry.offset
                    journal.entries[index].complete = entry.complete
                    journal.entries[index].metadataApplied = entry.metadataApplied
                    journal.entries[index].observedTargetDates = entry.observedTargetDates
                    journal.entries[index].targetProvenance = entry.targetProvenance
                    journal.entries[index].targetMACL = entry.targetMACL
                    journal.entries[index].ownedInode = entry.ownedInode
                    journal.entries[index].cancelRetired = entry.cancelRetired
                    journal.entries[index].linkCompanionDigest = entry.linkCompanionDigest
                }
                journal.state = state; journal.device = device
                journal.backupReady = backupReady; journal.moveProof = moveProof
                journal.moveSidecarProof = moveSidecarProof
                journal.quarantineCreated = quarantineCreated
                journal.cancelCleanupDone = cancelCleanupDone
                journal.cancelRestore = cancelRestore
                journal.payloadFlushUnconfirmed = payloadFlushUnconfirmed
                journal.previousNFSClaimProvenance = previousNFSClaimProvenance
            }
        }
        struct Loaded {
            var journal: Journal
            let base: Data
            var validBytes = 0
            var fileBytes = 0
            var sequence = 0
            var chain: Data
            var device: Int32?
            var inode: UInt64?
            var requiresHistoryProof = false
        }
        private static let name = "exclusive-progress-v1.bin"
        private static let magic = Data("OCNASP1\n".utf8)
        private static let maximum = 256 * 1024 * 1024
        private let fd: Int32
        private var offset: Int
        private var sequence: Int
        private var chain: Data
        private static func checksum(_ previous: Data, _ frame: Data) -> Data {
            var hash = SHA256(); hash.update(data: previous); hash.update(data: frame)
            return Data(hash.finalize())
        }
        static func load(_ stage: URL, journal: Journal, base: Data) throws -> Loaded {
            var loaded = Loaded(journal: journal, base: base, chain: base)
            let fd = open(stage.appendingPathComponent(name, isDirectory: false).path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            if fd < 0 {
                guard errno == ENOENT else { throw ioFailure(.invalidJournal) }
                return loaded
            }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw ioFailure(.invalidJournal) }
            guard info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == geteuid(), info.st_nlink == 1,
                  info.st_size >= 0, info.st_size <= maximum else { throw Failure.invalidJournal }
            var bytes = Data(count: Int(info.st_size)), readBytes = 0
            while readBytes < bytes.count {
                let wanted = bytes.count - readBytes
                let count = bytes.withUnsafeMutableBytes { pread(fd, $0.baseAddress!.advanced(by: readBytes), wanted, off_t(readBytes)) }
                guard count >= 0 else { throw ioFailure(.invalidJournal) }
                guard count > 0 else { throw Failure.invalidJournal }; readBytes += count
            }
            loaded.fileBytes = bytes.count; loaded.device = info.st_dev; loaded.inode = info.st_ino
            let header = magic + base
            if bytes.count < header.count {
                guard bytes == header.prefix(bytes.count) else { throw Failure.invalidJournal }
                return loaded // Creation died before its header; no deltas exist.
            }
            guard bytes.prefix(header.count) == header else { throw Failure.invalidJournal }
            loaded.validBytes = header.count
            while loaded.validBytes < bytes.count {
                let start = loaded.validBytes
                if bytes.count - start < 4 { break } // Uncommitted final write.
                let length = bytes[start..<(start + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                guard length > 0, length <= 16 * 1024 else { throw Failure.invalidJournal }
                let payloadEnd = start + 4 + Int(length), end = payloadEnd + 32
                if end > bytes.count { break }
                let next = checksum(loaded.chain, Data(bytes[start..<payloadEnd]))
                guard next == bytes[payloadEnd..<end] else { throw Failure.invalidJournal }
                let delta = try JSONDecoder().decode(Delta.self, from: bytes[(start + 4)..<payloadEnd])
                guard delta.sequence == loaded.sequence + 1 else { throw Failure.invalidJournal }
                try delta.apply(to: &loaded.journal)
                if delta.restoredDigest != nil { loaded.requiresHistoryProof = true }
                loaded.sequence = delta.sequence; loaded.chain = next; loaded.validBytes = end
            }
            // Inspection never truncates a partial tail. Only a locked resume
            // may remove that uncommitted tail, before appending its next record.
            return loaded
        }
        init(_ stage: URL, loaded: Loaded) throws {
            let parent = open(stage.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard parent >= 0 else { throw ioFailure(.invalidJournal) }; defer { close(parent) }
            let flags = O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | (loaded.inode == nil ? O_CREAT | O_EXCL : 0)
            let file = openat(parent, Self.name, flags, 0o600)
            guard file >= 0 else { throw ioFailure(.invalidJournal) }
            do {
                var info = stat()
                guard fstat(file, &info) == 0 else { throw ioFailure(.invalidJournal) }
                guard info.st_mode & S_IFMT == S_IFREG,
                      info.st_uid == geteuid(), info.st_nlink == 1, info.st_size == loaded.fileBytes,
                      loaded.inode == nil || (info.st_ino == loaded.inode && info.st_dev == loaded.device) else { throw Failure.invalidJournal }
                if loaded.fileBytes != loaded.validBytes {
                    guard ftruncate(file, off_t(loaded.validBytes)) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    try NASExclusiveCopy.synchronize(file)
                }
                if loaded.validBytes == 0 {
                    try Self.write(Self.magic + loaded.base, to: file, at: 0)
                    try NASExclusiveCopy.synchronize(file)
                    try NASExclusiveCopy.synchronize(parent)
                }
            } catch { close(file); throw error }
            fd = file; offset = max(loaded.validBytes, Self.magic.count + loaded.base.count)
            sequence = loaded.sequence; chain = loaded.chain
        }
        deinit { close(fd) }
        private static func write(_ data: Data, to fd: Int32, at offset: Int) throws {
            try data.withUnsafeBytes { bytes in
                try NASExclusiveCopy.writeAll(fd, bytes: bytes, offset: off_t(offset))
            }
        }
        private var pendingFrames = Data()
        private var deferredCompletions = 0
        func persist(_ journal: Journal, changed index: Int? = nil, restoredDigest: Data? = nil,
                     rewoundCheckpoint: Bool = false, batchCompletion: Bool = false) throws {
            let payload = try JSONEncoder().encode(Delta(journal, sequence: sequence + 1, index: index,
                restoredDigest: restoredDigest, rewoundCheckpoint: rewoundCheckpoint))
            guard !payload.isEmpty, payload.count <= 16 * 1024 else { throw Failure.unsupported }
            var length = UInt32(payload.count).bigEndian
            var frame = withUnsafeBytes(of: &length) { Data($0) }; frame.append(payload)
            let next = Self.checksum(chain, frame); frame.append(next)
            guard offset <= Self.maximum - frame.count else { throw Failure.unsupported }
            // Only already synced, replayable NTFS completions can wait.
            // Preserve each checksummed frame. A crash before the next write
            // rechecks the owned payload and reapplies metadata as necessary.
            // Claims, byte checkpoints, pause/cancel and final success always
            // commit the entire pending prefix before returning.
            if batchCompletion && deferredCompletions < 15 {
                pendingFrames.append(frame)
                deferredCompletions += 1
            } else {
                if pendingFrames.isEmpty {
                    try Self.write(frame, to: fd, at: offset)
                } else {
                    try Self.write(pendingFrames + frame, to: fd, at: offset - pendingFrames.count)
                }
                try NASExclusiveCopy.synchronize(fd)
                pendingFrames.removeAll(keepingCapacity: true)
                deferredCompletions = 0
            }
            offset += frame.count; sequence += 1; chain = next
        }
    }

    static func owner(_ fd: Int32) throws -> Data {
        let marker = try rawOwner(fd)
        if marker.count == 69, marker[36] == 1 { return Data(marker.prefix(36)) }
        return marker
    }
    private static func verifyTargetOwner(_ fd: Int32, at url: URL, entry: Entry, token: Data,
                                          targetReadbackFailure: (String) -> Void) throws {
        do {
            if entry.linkCompanionDigest != nil {
                var info = stat()
                guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFLNK,
                      info.st_ino == entry.ownedInode,
                      let claim = appleDoubleOwnershipMarker(at: url, device: info.st_dev),
                      claim[36] == 1, claim.prefix(36) == token else { throw Failure.changedTarget }
                return
            }
            do {
                guard try owner(fd) == token else { throw Failure.changedTarget }
            } catch Failure.changedTarget {
                // After unlinking a private alias, the NTFS vnode can still
                // resolve a descriptor's AppleDouble metadata by its old name.
                // Bind the public name to the recorded inode on both sides
                // of the named lookup before accepting its marker.
                guard !entry.directory, entry.symbolicLink == nil, let inode = entry.ownedInode,
                      isFSKitNTFS(url.deletingLastPathComponent()) else { throw Failure.changedTarget }
                var opened = stat()
                guard fstat(fd, &opened) == 0, opened.st_ino == inode, opened.st_nlink == 1,
                      opened.st_mode & S_IFMT == S_IFREG else { throw Failure.changedTarget }
                func sameFile() -> Bool {
                    var named = stat()
                    return lstat(url.path, &named) == 0 && named.st_dev == opened.st_dev &&
                        named.st_ino == inode && named.st_mode & S_IFMT == S_IFREG && named.st_nlink == 1
                }
                guard sameFile(), let marker = try ownershipAttribute(fd, named: Self.marker, at: url) ??
                    appleDoubleOwnershipMarker(at: url, device: opened.st_dev),
                      marker.count == 69, marker[36] == 1, marker.prefix(36) == token,
                      sameFile() else { throw Failure.changedTarget }
            }
        } catch Failure.changedTarget {
            targetReadbackFailure(entry.path)
            throw Failure.targetOwnershipLost
        }
    }
    private static func rawOwner(_ fd: Int32) throws -> Data {
        guard let value = try ownershipAttribute(fd, named: marker) ?? ownershipAttribute(fd, named: publicationClaim) else {
            throw Failure.changedTarget
        }
        return value
    }
    private static func ownershipAttribute(_ fd: Int32, named name: String, at url: URL? = nil) throws -> Data? {
        var bytes = [UInt8](repeating: 0, count: 128)
        while true {
            let count: Int
            if let url { count = getxattr(url.path, name, &bytes, bytes.count, 0, XATTR_NOFOLLOW) }
            else { count = fgetxattr(fd, name, &bytes, bytes.count, 0, 0) }
            if count >= 0 {
                guard count > 0 else { throw Failure.changedTarget }
                return Data(bytes.prefix(count))
            }
            let code = errno
            if code == EINTR { continue }
            if code == ENOATTR { return nil }
            if code == ERANGE { throw Failure.changedTarget }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    /// Read only the ownership attribute from the macOS AppleDouble layout.
    /// The vnode may still be caching the deleted alias, while the public
    /// companion already contains the durable marker. No attributes are imported.
    private static func appleDoubleOwnershipMarker(at url: URL, device: dev_t) -> Data? {
        let companion = url.deletingLastPathComponent().appendingNativePath("._" + url.lastPathComponent)
        let fd = open(companion.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_dev == device,
              info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_size >= 120 else { return nil }
        var header = [UInt8](repeating: 0, count: Int(min(info.st_size, 65_536)))
        let size = header.count
        guard pread(fd, &header, size, 0) == size else { return nil }
        func word(_ offset: Int) -> Int { header[offset..<(offset + 4)].reduce(0) { ($0 << 8) | Int($1) } }
        func half(_ offset: Int) -> Int { Int(header[offset]) << 8 | Int(header[offset + 1]) }
        // AppleDouble v2, two descriptors, Finder Info at offset 50,
        // followed by the 32-byte Finder Info and two bytes of padding.
        guard word(0) == 0x00051607, word(4) == 0x00020000, half(24) == 2,
              word(26) == 9, word(30) == 50, word(38) == 2, word(84) == 0x41545452 else { return nil }
        let limit = word(92), dataStart = word(96), dataEnd = dataStart + word(100)
        let entries = half(118)
        guard dataStart >= 120, dataStart <= size, dataEnd <= limit, limit <= info.st_size,
              50 + word(34) == limit, word(42) == limit,
              entries <= (dataStart - 120) / 12 else { return nil }
        let name = Array(marker.utf8) + [0]
        var cursor = 120
        var valueOffset: Int?
        for _ in 0..<entries {
            guard cursor + 11 < dataStart else { return nil }
            let offset = word(cursor), length = word(cursor + 4), nameLength = Int(header[cursor + 10])
            let nameStart = cursor + 11, nameEnd = nameStart + nameLength
            let next = (nameEnd + 3) & ~3
            guard nameLength > 0, next <= dataStart, header[nameEnd - 1] == 0,
                  offset >= dataStart, offset + length <= dataEnd else { return nil }
            if header[nameStart..<nameEnd].elementsEqual(name) {
                guard valueOffset == nil, length == 69 else { return nil }
                valueOffset = offset
            }
            cursor = next
        }
        guard let valueOffset else { return nil }
        var value = Data(count: 69)
        let read = value.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, off_t(valueOffset)) }
        var named = stat()
        guard read == value.count, lstat(companion.path, &named) == 0,
              named.st_dev == info.st_dev, named.st_ino == info.st_ino, named.st_size == info.st_size,
              named.st_ctimespec.tv_sec == info.st_ctimespec.tv_sec,
              named.st_ctimespec.tv_nsec == info.st_ctimespec.tv_nsec else { return nil }
        return value
    }
    private static func fileCreationMarker(token: Data, key: Data, path: String, info: stat) -> Data {
        // Bind the proof to the name and the inode observed after O_EXCL.
        // A copied xattr or a plain marker from a legacy job is insufficient.
        let identity = "\(info.st_ino):\(info.st_birthtimespec.tv_sec):\(info.st_birthtimespec.tv_nsec):\(info.st_uid):"
        var message = Data(identity.utf8)
        message.append(contentsOf: path.utf8)
        let proof = HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: key))
        return token + Data([1]) + Data(proof)
    }

    private static func usesPreparedFilePublication(_ journal: Journal, at parent: URL) -> Bool {
        if journal.directRenameClaim == true && journal.supportsSameDirectoryRename { return false }
        guard journal.privateExFATJournalParent == nil, journal.creationProofKey != nil else { return false }
        let type = filesystemType(parent)
        if type == "apfs" {
            return journal.move != true && journal.previousProof == nil && journal.entries.first?.directory == true
        }
        return isOpenCommanderNTFS(type) && pathconf(parent.path, _PC_LINK_MAX) > 1
    }

    /// A process can die just after exclusive creation, before the inode
    /// carries its claim. Leave that private name alone and use the next name.
    private static func openPreparedFile(_ directory: Int32, index: Int, journal: Journal, preparing: Entry? = nil,
                                         create: Bool, fault: (Checkpoint) throws -> Void) throws -> (String, Int32, stat, Data)? {
        let entry = preparing ?? journal.entries[index]
        guard let key = journal.creationProofKey else { throw Failure.invalidJournal }
        let token = Data(journal.id.utf8)
        for attempt in 0..<64 {
            let name = "prepared-file-\(index)-\(attempt)"
            let flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
            let existing = openat(directory, name, flags)
            if existing >= 0 {
                var keep = false
                defer { if !keep { close(existing) } }
                var info = stat()
                guard fstat(existing, &info) == 0 else { throw ioFailure(.changedTarget) }
                guard info.st_dev == journal.device, info.st_mode & S_IFMT == S_IFREG,
                      let claim = try ownershipAttribute(existing, named: publicationClaim),
                      claim == fileCreationMarker(token: token, key: key, path: entry.path, info: info) else {
                    if entry.ownedInode == info.st_ino { throw Failure.changedTarget }
                    continue
                }
                guard (1...2).contains(info.st_nlink), info.st_size == (entry.preparedBytes ?? 0),
                      info.st_size >= 0, info.st_size <= entry.size,
                      entry.ownedInode == nil || entry.ownedInode == info.st_ino else { throw Failure.changedTarget }
                keep = true
                return (name, existing, info, claim)
            }
            if errno == ELOOP { continue }
            guard errno == ENOENT else { throw ioFailure(.changedTarget) }
            guard create else { return nil }
            let fd = openat(directory, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw ioFailure(.conflict) }
            do {
                try fault(.createdUnclaimedPrivateFile)
                var info = stat()
                guard fstat(fd, &info) == 0, info.st_dev == journal.device, info.st_nlink == 1,
                      info.st_mode & S_IFMT == S_IFREG, info.st_size == 0 else { throw Failure.changedTarget }
                let claim = fileCreationMarker(token: token, key: key, path: entry.path, info: info)
                let tagged = claim.withUnsafeBytes {
                    fsetxattr(fd, publicationClaim, $0.baseAddress, $0.count, 0, XATTR_CREATE)
                }
                guard tagged == 0 else { throw ioFailure(.unsupported) }
                try synchronize(fd)
                try synchronizePreparedCompanion(name, in: directory, device: info.st_dev)
                try synchronize(directory)
                return (name, fd, info, claim)
            } catch {
                close(fd)
                throw error
            }
        }
        throw Failure.changedTarget
    }

    private static func matchesPreparedName(_ directory: Int32, _ name: String, _ expected: stat) throws -> Bool? {
        var info = stat()
        if fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }
            throw ioFailure(.changedTarget)
        }
        return info.st_dev == expected.st_dev && info.st_ino == expected.st_ino &&
            info.st_mode & S_IFMT == S_IFREG && info.st_size == expected.st_size
    }

    private static func confirmPreparedPublication(_ destination: URL, claim: Data, info: stat) throws {
        let fd = open(destination.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw ioFailure(.changedTarget) }
        defer { close(fd) }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_dev == info.st_dev,
              opened.st_ino == info.st_ino, opened.st_nlink == 2, opened.st_size == info.st_size else { throw Failure.changedTarget }
        // The VFS can store attributes in an AppleDouble file for each name.
        // Keep the authenticated private name until the public name offers
        // the same proof, either on the inode or in its own companion.
        // Reading the private attribute after opening the public name can
        // resolve the shared vnode's attribute lookup through the public name.
        if try ownershipAttribute(fd, named: publicationClaim) == claim { return }
        try verifyCompanionName(for: destination)
        if let existing = try ownershipAttribute(fd, named: marker) {
            guard existing == claim else { throw Failure.changedTarget }
        } else {
            try claim.withUnsafeBytes { bytes in
                try writeMetadata { fsetxattr(fd, marker, bytes.baseAddress, bytes.count, 0, XATTR_CREATE) }
            }
        }
        try synchronize(fd)
        let parent = open(destination.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw ioFailure(.changedTarget) }
        defer { close(parent) }
        let name = destination.lastPathComponent
        guard try matchesPreparedName(parent, name, info) == true,
              try ownershipAttribute(fd, named: marker) == claim else { throw Failure.changedTarget }
        try synchronizePreparedCompanion(name, in: parent, device: info.st_dev)
        try synchronize(parent)
    }

    private static func synchronizePreparedCompanion(_ name: String, in parent: Int32, device: dev_t) throws {
        let companion = openat(parent, "._" + name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if companion >= 0 {
            defer { close(companion) }
            var sidecar = stat()
            guard fstat(companion, &sidecar) == 0, sidecar.st_dev == device,
                  sidecar.st_mode & S_IFMT == S_IFREG else { throw Failure.changedTarget }
            try synchronize(companion)
        } else if errno != ENOENT { throw ioFailure(.changedTarget) }
    }

    private static func publishPreparedFile(at destination: URL, stage: URL, stageInfo: stat, index: Int,
                                            journal: inout Journal, log: ProgressLog,
                                            fault: (Checkpoint) throws -> Void) throws {
        let stageFD = open(stage.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard stageFD >= 0 else { throw ioFailure(.changedTarget) }
        defer { close(stageFD) }
        let parentFD = open(destination.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parentFD >= 0 else { throw ioFailure(.changedTarget) }
        defer { close(parentFD) }
        var openedStage = stat(), parentInfo = stat(), current = stat()
        guard fstat(stageFD, &openedStage) == 0, openedStage.st_dev == journal.device,
              openedStage.st_ino == stageInfo.st_ino, privateDirectory(openedStage, at: stage),
              fstat(parentFD, &parentInfo) == 0, parentInfo.st_dev == journal.device else { throw Failure.changedTarget }
        let entry = journal.entries[index]
        let name = destination.lastPathComponent
        let missing = fstatat(parentFD, name, &current, AT_SYMLINK_NOFOLLOW) != 0
        if missing, errno != ENOENT { throw ioFailure(.changedTarget) }
        // An older pending transfer may already have an authenticated public
        // empty file. Keep its original verification and recovery route.
        guard let (privateName, fd, info, claim) = try openPreparedFile(stageFD, index: index, journal: journal,
                                                                create: missing && !entry.owned, fault: fault) else { return }
        defer { close(fd) }
        let published = try matchesPreparedName(parentFD, name, info)
        guard published != false else { throw Failure.conflict }
        guard try matchesPreparedName(stageFD, privateName, info) == true,
              (published == true ? info.st_nlink == 2 : info.st_nlink == 1) else { throw Failure.changedTarget }
        if !entry.owned {
            journal.entries[index].owned = true
            journal.entries[index].ownedInode = info.st_ino
            try log.persist(journal, changed: index)
        }
        if published == nil {
            try fault(.beforePreparedPublication)
            guard linkat(stageFD, privateName, parentFD, name, 0) == 0 else { throw ioFailure(.conflict) }
            try synchronize(parentFD)
            try fault(.publishedPreparedFile)
        }
        guard try matchesPreparedName(parentFD, name, info) == true,
              try matchesPreparedName(stageFD, privateName, info) == true,
              fstat(fd, &current) == 0, current.st_nlink == 2 else { throw Failure.changedTarget }
        try confirmPreparedPublication(destination, claim: claim, info: info)
        guard try matchesPreparedName(stageFD, privateName, info) == true,
              try matchesPreparedName(parentFD, name, info) == true else { throw Failure.changedTarget }
        guard unlinkat(stageFD, privateName, 0) == 0 else { throw ioFailure(.changedTarget) }
        // A vnode may report the private alias's xattr until unlink.
        // While still holding the authenticated descriptor, confirm the
        // sole public name. Never reconstruct a lost claim on a later retry.
        if journal.directTreeClaims == true, entry.preparedBytes != nil, isFSKitNTFS(destination.deletingLastPathComponent()) {
            guard fstat(fd, &current) == 0, current.st_nlink == 1,
                  try matchesPreparedName(parentFD, name, info) == true else { throw Failure.changedTarget }
            if appleDoubleOwnershipMarker(at: destination, device: info.st_dev) == nil {
                let publicFD = openat(parentFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard publicFD >= 0 else { throw ioFailure(.changedTarget) }
                defer { close(publicFD) }
                var sole = stat()
                guard fstat(publicFD, &sole) == 0, sole.st_dev == info.st_dev, sole.st_ino == info.st_ino,
                      sole.st_nlink == 1, sole.st_size == info.st_size else { throw Failure.changedTarget }
                if let existing = try ownershipAttribute(publicFD, named: marker) {
                    guard existing == claim else { throw Failure.changedTarget }
                } else {
                    try claim.withUnsafeBytes { bytes in
                        try writeMetadata { fsetxattr(publicFD, marker, bytes.baseAddress, bytes.count, 0, XATTR_CREATE) }
                    }
                }
                try synchronizePreparedCompanion(name, in: parentFD, device: info.st_dev)
            }
        }
        try synchronize(stageFD)
        try fault(.taggedUncheckpointedFile)
    }
    static func resume(_ stage: URL, earlyExFAT: EarlyExFAT? = nil, control: () -> Control = { .proceed },
                       progress: (Int64) -> Void = { _ in }, fileProgress: (Int, Int) -> Void = { _, _ in },
                       fault: (Checkpoint) throws -> Void = { _ in },
                       activity: (DurableFileCopy.Activity) -> Void = { _ in },
                       discardCancelledPayload: Bool = false, allowUnpreservedDates: Bool = false,
                       allowUnconfirmedPayloadFlush: Bool = true,
                       privateSMBDeletion: (recovery: URL, original: URL, inventory: [String: Data])? = nil,
                       targetReadbackFailure: (String) -> Void = { _ in }) throws -> State {
        let lock = try VolumeIdentity.openVerifiedStageLock(stage, named: "lock") { info in
            guard privateDirectory(info, at: stage) else { throw Failure.invalidJournal }
            _ = try verifiedTarget(readBaseJournal(stage).journal)
        }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw ioFailure(.conflict) }
        defer { _ = flock(lock, LOCK_UN) }
        let loaded = try loadJournal(stage)
        var journal = loaded.journal
        let stageInfo = try directory(stage)
        journal.device = try verifiedTarget(journal)
        guard !loaded.requiresHistoryProof || privateSMBDeletion != nil else { throw Failure.invalidJournal }
        var repairs: [(Int, Data)] = []
        if let (recovery, original, inventory) = privateSMBDeletion {
            let items = recovery.deletingLastPathComponent()
            let recoveryRoot = items.deletingLastPathComponent()
            let prefix = ".OpenCommanderUndo-"
            let name = recoveryRoot.lastPathComponent
            guard journal.isSameShareSMBRestore,
                  journal.source == recovery.path, journal.target == original.path,
                  recovery.lastPathComponent.utf8.elementsEqual(original.lastPathComponent.utf8),
                  items.lastPathComponent == "items", stage.deletingLastPathComponent().path == items.path,
                  recoveryRoot.deletingLastPathComponent().path == original.deletingLastPathComponent().path,
                  name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
                  privateDirectory(try directory(items), at: items),
                  privateDirectory(try directory(recoveryRoot), at: recoveryRoot) else { throw Failure.invalidJournal }
            guard journal.entries.count == inventory.count else { throw Failure.changedSource }
            let lastOwned = journal.entries.lastIndex(where: \.owned)
            for (index, entry) in journal.entries.enumerated() {
                guard let expected = inventory[entry.path] else { throw Failure.changedSource }
                if expected == (entry.directory ? Data() : entry.digest) { continue }
                // Keep the original plan and append the sealed History digest
                // only for a leaf past all existing output. Resume will recheck
                // that output in order before it reaches the corrected leaf.
                guard let lastOwned, lastOwned < index, journal.state == .copying || journal.state == .paused,
                      entry.canRepairUnwrittenDigest, expected.count == 32 else { throw Failure.changedSource }
                var existing = stat()
                let path = original.appendingPathComponent(entry.path).path
                guard lstat(path, &existing) != 0 else { throw Failure.changedTarget }
                guard errno == ENOENT else { throw ioFailure(.changedTarget) }
                repairs.append((index, expected))
            }
        }
        let log = try ProgressLog(stage, loaded: loaded)
        func transferFromJournal() throws -> State {
            try transfer(stage, stageInfo: stageInfo, journal: &journal, log: log, earlyExFAT: earlyExFAT, control: control, progress: progress,
                         fileProgress: fileProgress, fault: fault, activity: activity, allowUnpreservedDates: allowUnpreservedDates,
                         allowUnconfirmedPayloadFlush: allowUnconfirmedPayloadFlush,
                         confirmPrivateSMBRecovery: privateSMBDeletion != nil, targetReadbackFailure: targetReadbackFailure)
        }
        let result: State
        do {
            for (index, digest) in repairs {
                let command = control()
                guard command == .proceed else { throw ControlInterruption(command: command) }
                try log.persist(journal, changed: index, restoredDigest: digest)
                journal.entries[index].digest = digest
            }
            do { result = try transferFromJournal() }
            catch Failure.smbReplacementRefused {
                // A fresh SMB rename can fail while the alternate spelling's
                // vnode is being retired. Once the first handles are closed,
                // reenter the journal once to recheck the backup and the claim.
                result = try transferFromJournal()
            }
        } catch let interrupted as ControlInterruption {
            journal.state = interrupted.command == .cancel ? .cancelled : .paused
            try log.persist(journal)
            result = journal.state
        }
        if result == .cancelled, discardCancelledPayload, journal.cancelCleanupDone != true,
           try reconcileCancellation(stage, stageInfo: stageInfo, journal: &journal, log: log, fault: fault,
                                     targetReadbackFailure: targetReadbackFailure) {
            journal.cancelCleanupDone = true
            try log.persist(journal)
        }
        return result
    }
    private static func readJournal(_ stage: URL) throws -> Journal { try loadJournal(stage).journal }
    private static func loadJournal(_ stage: URL) throws -> ProgressLog.Loaded {
        let (journal, data) = try readBaseJournal(stage)
        return try ProgressLog.load(stage, journal: journal, base: Data(SHA256.hash(data: data)))
    }
    private static func readBaseJournal(_ stage: URL) throws -> (journal: Journal, data: Data) {
        let stageInfo = try directory(stage, reportMissing: true)
        guard privateDirectory(stageInfo, at: stage) else { throw Failure.invalidJournal }
        let journalFD = open(stage.appendingPathComponent("exclusive.json", isDirectory: false).path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard journalFD >= 0 else { throw ioFailure(.invalidJournal) }
        defer { close(journalFD) }
        var journalInfo = stat()
        guard fstat(journalFD, &journalInfo) == 0 else { throw ioFailure(.invalidJournal) }
        guard journalInfo.st_mode & S_IFMT == S_IFREG,
              journalInfo.st_size > 0, journalInfo.st_size <= 64 * 1024 * 1024 else { throw Failure.invalidJournal }
        var data = Data(count: Int(journalInfo.st_size))
        var readBytes = 0
        while readBytes < data.count {
            let wanted = data.count - readBytes
            let count = data.withUnsafeMutableBytes { pread(journalFD, $0.baseAddress!.advanced(by: readBytes), wanted, off_t(readBytes)) }
            guard count >= 0 else { throw ioFailure(.invalidJournal) }
            guard count > 0 else { throw Failure.invalidJournal }; readBytes += count
        }
        let journal = try JSONDecoder().decode(Journal.self, from: data)
        if let alias = journal.smbReplacementAlias {
            guard journal.previousProof != nil, journal.targetVolume?.hasPrefix("smb:") == true,
                  matchesSMBReplacementAlias(alias, targetName: URL.nativeFileURL(journal.target).lastPathComponent) else {
                throw Failure.invalidJournal
            }
        }
        if let expected = journal.privateExFATJournalParent {
            let parent = stage.deletingLastPathComponent()
            let info = try directory(parent)
            guard expected == parent.path, filesystemType(parent) == "apfs",
                  info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
                  journal.move != true || journal.sourceVolume != nil,
                  (journal.previousProof == nil) == (journal.previousMetadataProof == nil),
                  journal.targetVolume != nil else {
                throw Failure.invalidJournal
            }
        }
        guard (1...2).contains(journal.version), stage.lastPathComponent == ".OpenCommanderExclusive-" + journal.id,
              journal.payloadFlushUnconfirmed == nil, journal.previousNFSClaimProvenance == nil,
              journal.ntfsSourceRetention != true || (journal.move == true && journal.sourceVolume?.hasPrefix("ntfs:") == true),
              journal.creationProofKey == nil || journal.creationProofKey?.count == 32,
              UUID(uuidString: journal.id) != nil, !journal.entries.isEmpty, journal.entries.count <= 100_000,
              journal.entries[0].path.isEmpty, Set(journal.entries.map(\.path)).count == journal.entries.count,
              journal.entries.allSatisfy({ entry in entry.observedTargetDates == nil && entry.targetProvenance == nil && entry.targetMACL == nil && entry.linkCompanionDigest == nil &&
                  entry.size >= 0 && entry.offset >= 0 && entry.offset <= entry.size &&
                  (entry.path.isEmpty || (!entry.path.hasPrefix("/") && entry.path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." })) }) else { throw Failure.invalidJournal }
        for entry in journal.entries {
            guard let original = entry.originalPath else { continue }
            let parts = original.components(separatedBy: "/")
            guard journal.move != true, journal.previousProof == nil, !original.contains("\0"),
                  parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  parts.map(ntfsCopyName).joined(separator: "/").utf8.elementsEqual(entry.path.utf8)
            else { throw Failure.invalidJournal }
        }
        return (journal, data)
    }
    private static func verifiedTarget(_ journal: Journal) throws -> Int32 {
        guard journal.target.hasPrefix("/"), !journal.target.contains("\0") else { throw Failure.invalidJournal }
        let parent = URL(fileURLWithPath: journal.target).deletingLastPathComponent()
        let device = try directory(parent, reportMissing: true).st_dev
        if let expected = journal.targetVolume {
            guard try volume(parent, matching: expected) == expected else { throw DurableFileCopy.Failure.targetVolumeChanged }
        } else {
            guard device == journal.device else { throw DurableFileCopy.Failure.targetVolumeChanged }
        }
        if let modified = journal.previousNFSModified {
            guard journal.previousProof != nil, journal.previousMetadataProof != nil,
                  isNFSVolumeToken(journal.targetVolume),
                  (0..<1_000_000_000).contains(modified.nanoseconds) else { throw Failure.invalidJournal }
        }
        if journal.retainsLoopbackNFSSource {
            guard journal.move == true, journal.hasLoopbackNFSSource, filesystemType(parent) == "apfs" else {
                throw Failure.invalidJournal
            }
        }
        if journal.privateExFATJournalParent != nil {
            let sourceParent = URL(fileURLWithPath: journal.source).deletingLastPathComponent()
            if journal.move == true {
                _ = try directory(sourceParent, reportMissing: true)
                guard try volume(sourceParent, matching: journal.sourceVolume) == journal.sourceVolume else {
                    throw DurableFileCopy.Failure.sourceVolumeChanged
                }
            }
            let move = journal.move == true, replace = journal.previousProof != nil
            guard usesPrivateLoopbackNFSJournal(from: sourceParent, to: parent, move: move) ||
                usesPrivateExFATJournal(from: sourceParent, to: parent, move: move, replace: replace)
            else { throw Failure.invalidJournal }
        }
        return device
    }
    private static func reconcileCancellation(_ stage: URL, stageInfo: stat, journal: inout Journal, log: ProgressLog,
                                              fault: (Checkpoint) throws -> Void,
                                              targetReadbackFailure: (String) -> Void) throws -> Bool {
        guard stageInfo.st_dev == journal.device || journal.privateExFATJournalParent != nil else { return false }
        if let expected = journal.moveProof {
            // A move can be cancelled after recording its intent but before
            // the source rename. Require positive evidence before rollback.
            let source = URL(fileURLWithPath: journal.source)
            let retained = quarantine(journal)
            let root = retained.deletingLastPathComponent()
            let info = try directory(root, reportMissing: true)
            if let expectedVolume = journal.sourceVolume {
                guard try volume(source.deletingLastPathComponent(), matching: expectedVolume) == expectedVolume else {
                    throw DurableFileCopy.Failure.sourceVolumeChanged
                }
            }
            try verifyMoveRecovery(journal)
            let externalSource = journal.privateExFATJournalParent != nil && isExFAT(source.deletingLastPathComponent())
            guard journal.quarantineCreated == true, externalSource || privateDirectory(info, at: root),
                  try NativeDirectoryContents.children(of: root).isEmpty,
                  try proof(source) == expected else { throw Failure.changedSource }
        }
        guard let previous = journal.previousProof else {
            guard journal.entries.contains(where: { $0.owned }) else { return false }
            return try discardCancelledOutput(stage, stageInfo: stageInfo, journal: &journal, log: log, fault: fault,
                                              targetReadbackFailure: targetReadbackFailure)
        }
        guard let expectedMetadata = journal.previousMetadataProof else { return false }
        let target = URL(fileURLWithPath: journal.target)
        let backup = replacementBackup(journal, stage: stage)
        let token = Data(journal.id.utf8)

        func verifyPrevious(_ url: URL, requireClaim: Bool) throws {
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw ioFailure(.changedTarget) }
            defer { close(fd) }
            var initial = stat(), current = stat()
            guard fstat(fd, &initial) == 0, initial.st_dev == journal.device,
                  try proof(url) == previous else { throw Failure.changedTarget }
            var bytes = [UInt8](repeating: 0, count: 128)
            let count = fgetxattr(fd, replaceClaim, &bytes, bytes.count, 0, 0)
            if count < 0, errno != ENOATTR { throw ioFailure(.changedTarget) }
            let claimed = count == token.count && Data(bytes.prefix(max(0, count))) == token
            guard !requireClaim || claimed else { throw Failure.changedTarget }
            // Without a retained backup or our claim, cancelling does not
            // change the destination. Keep metadata edited after planning.
            if claimed {
                if !requireClaim, journal.previousNFSModified != nil, journal.privateExFATJournalParent != nil {
                    _ = try verifiedClaimProvenance(url, descriptor: fd, journal: journal)
                } else if try replacementFingerprint(url, journal: journal) != expectedMetadata {
                    throw Failure.previousReplacementMetadataChanged
                }
            }
            guard lstat(url.path, &current) == 0, current.st_ino == initial.st_ino,
                  current.st_dev == initial.st_dev else { throw Failure.changedTarget }
            if claimed, !requireClaim {
                if fremovexattr(fd, replaceClaim, 0) != 0 {
                    let code = errno
                    let failure = ioFailure(.changedTarget)
                    if [ENOTDIR, ENOTSUP, EOPNOTSUPP].contains(code),
                       initial.st_mode & S_IFMT == S_IFDIR, isSMB(url.deletingLastPathComponent()) {
                        throw Failure.replacementClaimRemovalUnsupported
                    }
                    throw failure
                }
                try synchronize(fd)
            }
        }

        var info = stat()
        if lstat(backup.path, &info) != 0 {
            guard errno == ENOENT, journal.backupReady != true, journal.cancelRestore == nil,
                  !journal.entries.contains(where: { $0.owned }) else { throw Failure.changedTarget }
            try verifyPrevious(target, requireClaim: false)
            return true
        }
        if journal.privateExFATJournalParent != nil {
            close(try openTargetRecovery(journal, create: false))
        }
        if journal.previousNFSModified != nil, journal.backupReady != true {
            try verifyRetainedNFSReplacement(backup, journal: journal)
        }
        try verifyPrevious(backup, requireClaim: true)
        let restoration: URL
        if let saved = journal.cancelRestore {
            restoration = stage.appendingPathComponent(".OpenCommanderExclusive-" + saved.id.uuidString, isDirectory: true)
        } else {
            guard try discardCancelledOutput(stage, stageInfo: stageInfo, journal: &journal, log: log, fault: fault,
                                             targetReadbackFailure: targetReadbackFailure) else {
                throw Failure.conflict
            }
            restoration = try create(source: backup, target: target, journalParent: stage,
                                     privateExFATJournal: journal.privateExFATJournalParent != nil &&
                                         isExFAT(target.deletingLastPathComponent()),
                                     privateLoopbackNFSJournal: journal.privateExFATJournalParent != nil &&
                                         isLoopbackNFS(target.deletingLastPathComponent()))
        }
        let restore = try inspect(restoration)
        guard restore.source == backup.path, restore.target == target.path, restore.move != true,
              restore.previousProof == nil, let id = UUID(uuidString: restore.id),
              try replacementProof(restore.entries.map(PlannedEntry.init),
                                   provenance: journal.previousNFSClaimProvenance) == expectedMetadata else {
            throw Failure.changedTarget
        }
        let bound = CancelRestore(id: id, plan: try planFingerprint(restore))
        if let saved = journal.cancelRestore {
            guard saved == bound else { throw Failure.changedTarget }
        } else {
            journal.cancelRestore = bound
            try log.persist(journal)
        }
        guard try resume(restoration, fault: fault) == .completed else { throw Failure.changedTarget }
        try fault(.cancelRestoredPrevious)
        try verifyCompletedCopy(inspect(restoration), stage: restoration, previousFingerprint: nil)
        guard try proof(target) == previous else { throw Failure.changedTarget }
        return true
    }
    private static func discardCancelledOutput(_ stage: URL, stageInfo: stat, journal: inout Journal, log: ProgressLog,
                                               fault: (Checkpoint) throws -> Void,
                                               targetReadbackFailure: (String) -> Void) throws -> Bool {
        let target = URL(fileURLWithPath: journal.target)
        let source = URL(fileURLWithPath: journal.source)
        let token = Data(journal.id.utf8)
        let separateRecovery = journal.privateExFATJournalParent != nil
        let exFAT = separateRecovery && isExFAT(target.deletingLastPathComponent())
        let smb = isSMB(target.deletingLastPathComponent())
        let recoveryURL = separateRecovery ? cancellationRecovery(journal) : stage
        guard try verifiedTarget(journal) == journal.device else { throw Failure.changedTarget }
        let recovery = separateRecovery ? try openTargetRecovery(journal, create: true) :
            open(recoveryURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard recovery >= 0 else { throw ioFailure(.changedTarget) }
        defer { close(recovery) }
        var recoveryInfo = stat()
        guard fstat(recovery, &recoveryInfo) == 0, recoveryInfo.st_dev == journal.device,
              separateRecovery || recoveryInfo.st_ino == stageInfo.st_ino,
              try verifiedTarget(journal) == journal.device else { throw Failure.changedTarget }

        func item(_ directory: Int32, _ name: String) throws -> stat? {
            var info = stat()
            if fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { return info }
            if errno == ENOENT { return nil }
            throw ioFailure(.changedTarget)
        }
        let directories = Dictionary(uniqueKeysWithValues: journal.entries.filter(\.directory).map { ($0.path, $0) })
        let preparedPublication = usesPreparedFilePublication(journal, at: target.deletingLastPathComponent())
        var discardedAll = true
        for index in journal.entries.indices.reversed() {
            let entry = journal.entries[index]
            let location = entry.path.isEmpty ? target : target.appendingPathComponent(entry.path, isDirectory: entry.directory)
            if preparedPublication, !entry.directory, entry.symbolicLink == nil, !entry.complete, entry.offset == 0,
               let (name, fd, info, claim) = try openPreparedFile(recovery, index: index, journal: journal,
                                                            create: false, fault: fault) {
                defer { close(fd) }
                let published = try matchesPreparedName(AT_FDCWD, location.path, info) == true
                guard info.st_nlink == (published ? 2 : 1),
                      !published || entry.ownedInode == info.st_ino,
                      try matchesPreparedName(recovery, name, info) == true else { throw Failure.changedTarget }
                if published { try confirmPreparedPublication(location, claim: claim, info: info) }
                guard unlinkat(recovery, name, 0) == 0 else { throw ioFailure(.changedTarget) }
                try synchronize(recovery)
                // No publication occurred, or another process won the name.
                // The ordinary retirement path must not inspect that object.
                if !published { continue }
            }
            if entry.symbolicLink != nil {
                let name = "symbolic-link-\(index)"
                if let info = try item(recovery, name) {
                    let fd = openat(recovery, name, O_RDONLY | O_SYMLINK | O_CLOEXEC)
                    guard fd >= 0 else { throw ioFailure(.changedTarget) }
                    defer { close(fd) }
                    var opened = stat(), current = stat()
                    // A buggy driver may stop exposing the private link's
                    // target after adding xattrs. The authenticated inode
                    // still proves which private name we may unlink.
                    if let key = journal.creationProofKey,
                       fstat(fd, &opened) == 0, opened.st_mode & S_IFMT == S_IFLNK,
                       opened.st_dev == journal.device, opened.st_ino == info.st_ino,
                       (try? rawOwner(fd)) == fileCreationMarker(token: token, key: key, path: entry.path, info: opened),
                       fstatat(recovery, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                       current.st_dev == opened.st_dev, current.st_ino == opened.st_ino {
                        let probe = "symbolic-link-check-\(index)"
                        if let alias = try item(recovery, probe) {
                            guard alias.st_dev == opened.st_dev, alias.st_ino == opened.st_ino,
                                  unlinkat(recovery, probe, 0) == 0 else { throw Failure.changedTarget }
                        }
                        let temporary = stage.appendingNativePath(name)
                        if let targetBytes = entry.symbolicLink,
                           (try? NativeSymbolicLink(at: temporary).target) != targetBytes {
                            // lwext4 can also misclassify the link during
                            // unlink. Remove only metadata written to our
                            // authenticated private inode, then recheck it.
                            for attribute in [timestampsMarker, modeMarker, hiddenMarker] + (entry.metadata?.attributes.keys.sorted() ?? []) {
                                let removed = fremovexattr(fd, attribute, 0)
                                guard removed == 0 || errno == ENOATTR else { throw ioFailure(.changedTarget) }
                            }
                            guard (try? NativeSymbolicLink(at: temporary).target) == targetBytes else {
                                discardedAll = false
                                continue
                            }
                        }
                        guard unlinkat(recovery, name, 0) == 0 else { throw ioFailure(.changedTarget) }
                        try synchronize(recovery)
                    } else { discardedAll = false }
                }
            }
            guard entry.owned else { continue }
            guard let inode = entry.ownedInode else { discardedAll = false; continue }
            let name = location.lastPathComponent
            let recoveryName = entry.path.isEmpty ? "cancelled-output" : "cancelled-output-\(index)"
            let retired = try item(recovery, recoveryName)
            if retired == nil, entry.cancelRetired == true { continue }

            func verify(_ directory: Int32, _ name: String, at url: URL, retired: Bool = false) throws -> Bool {
                let fd = openat(directory, name, O_RDONLY | entry.noFollowOpenFlag | O_NONBLOCK | O_CLOEXEC)
                guard fd >= 0 else { throw ioFailure(.changedTarget) }
                defer { close(fd) }
                var info = stat()
                // exFAT can synthesize inodes per mount, and SMB can assign a
                // new inode when the file is renamed into private recovery.
                // Verify the marker and bytes even when the inode is stable.
                guard fstat(fd, &info) == 0, info.st_dev == journal.device,
                      exFAT || (retired && smb) || info.st_ino == inode,
                      info.st_mode & S_IFMT == entry.kind,
                      try owner(fd) == token else { throw Failure.changedTarget }
                if let link = entry.symbolicLink {
                    guard try linkMatches(url, descriptor: fd, target: link, inode: inode) else { throw Failure.changedTarget }
                    return true
                }
                if entry.directory {
                    return try matchesChildren(of: fd, expected: [])
                }
                guard info.st_nlink == 1, info.st_size >= entry.offset, info.st_size <= entry.size else { throw Failure.changedTarget }
                if entry.complete {
                    guard info.st_size == entry.size, try targetContentsMatch(fd, entry: entry) else {
                        if !retired { targetReadbackFailure(entry.path) }
                        throw Failure.changedTarget
                    }
                } else {
                    let origin = entry.sourcePath.isEmpty ? source : source.appendingPathComponent(entry.sourcePath, isDirectory: entry.directory)
                    guard try sourceDigest(origin) == entry.digest else { throw Failure.changedSource }
                    let input = open(origin.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                    guard input >= 0 else { throw ioFailure(.changedSource) }
                    defer { close(input) }
                    try useUncachedSMBSource(input, size: entry.size)
                    var left = [UInt8](repeating: 0, count: 1024 * 1024), right = left
                    var offset: off_t = 0
                    while offset < info.st_size {
                        let count = min(left.count, Int(info.st_size - offset))
                        do {
                            try verifyExistingBlock(source: input, target: fd, sourceBuffer: &left, targetBuffer: &right,
                                                    count: count, offset: offset)
                        } catch Failure.changedTarget {
                            if !retired { targetReadbackFailure(entry.path) }
                            throw Failure.changedTarget
                        }
                        offset += off_t(count)
                    }
                }
                if entry.metadataApplied == true {
                    guard let expected = entry.targetMetadata, try verifyMetadata(expected, at: url) else { throw Failure.changedTarget }
                }
                guard let current = try item(directory, name), current.st_dev == info.st_dev,
                      current.st_ino == info.st_ino, current.st_nlink == 1,
                      current.st_mode == info.st_mode, current.st_flags == info.st_flags,
                      current.st_size == info.st_size, current.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
                      current.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec else { throw Failure.changedTarget }
                return true
            }

            if retired == nil {
                let parent = location.deletingLastPathComponent()
                let expectedParent: stat
                do { expectedParent = try directory(parent, reportMissing: true) }
                catch let error as POSIXError where error.code == .ENOENT { continue }
                let publicDirectory = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard publicDirectory >= 0 else { throw ioFailure(.changedTarget) }
                defer { close(publicDirectory) }
                var publicInfo = stat()
                guard fstat(publicDirectory, &publicInfo) == 0, publicInfo.st_dev == journal.device,
                      publicInfo.st_ino == expectedParent.st_ino else { throw Failure.changedTarget }
                if !entry.path.isEmpty {
                    let parentEntry = directories[(entry.path as NSString).deletingLastPathComponent]
                    guard parentEntry?.owned == true, exFAT || parentEntry?.ownedInode == publicInfo.st_ino,
                          try owner(publicDirectory) == token else { throw Failure.changedTarget }
                }
                guard try item(publicDirectory, name) != nil else { continue }
                guard try verify(publicDirectory, name, at: location) else { discardedAll = false; continue }
                // The destination belongs to this locked journal. On exFAT
                // retain retired objects because POSIX access masks are synthetic.
                if separateRecovery { guard try owner(recovery) == token else { throw Failure.changedTarget } }
                guard try item(recovery, recoveryName) == nil else { throw Failure.changedTarget }
                guard renameat(publicDirectory, name, recovery, recoveryName) == 0 else { throw ioFailure(.changedTarget) }
                try synchronize(publicDirectory); try synchronize(recovery)
                try fault(.cancelRetiredOutput)
                if try (!exFAT && !smb && item(recovery, recoveryName)?.st_ino != inode) ||
                    (entry.directory && !verify(recovery, recoveryName, at: recoveryURL.appendingPathComponent(recoveryName, isDirectory: true), retired: true)) {
                    _ = renameatx_np(recovery, recoveryName, publicDirectory, name, UInt32(RENAME_EXCL))
                    throw Failure.changedTarget
                }
            }
            guard try verify(recovery, recoveryName,
                             at: recoveryURL.appendingPathComponent(recoveryName, isDirectory: entry.directory), retired: true) else {
                // Foreign contents added during retirement remain recoverable.
                // Never recursively unlink a directory.
                throw Failure.changedTarget
            }
            if entry.cancelRetired != true {
                journal.entries[index].cancelRetired = true
                try log.persist(journal, changed: index)
            }
            if separateRecovery { continue }
            guard unlinkat(recovery, recoveryName, entry.directory ? AT_REMOVEDIR : 0) == 0 else { throw ioFailure(.changedTarget) }
            try synchronize(recovery)
        }
        return discardedAll
    }
    private static func refreshPublishedExt4LinkCount(_ destination: URL, entry: Entry, target: Data,
                                                      device: dev_t, token: Data, key: Data) throws {
        guard CommanderFileProperties.isLocalExt4(at: destination.deletingLastPathComponent()) else { return }
        let fd = open(destination.path, O_RDONLY | O_SYMLINK | O_CLOEXEC)
        guard fd >= 0 else { throw ioFailure(.changedTarget) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_dev == device, let inode = entry.ownedInode,
              try linkMatches(destination, descriptor: fd, target: target, inode: inode) else { throw Failure.changedTarget }
        guard info.st_nlink != 1 else { return }

        // Ext4Kit can report an outdated count after we unlink the private
        // name. Reapply the verified, unchanged native modification
        // time to refresh the vnode, then still require exactly one link.
        guard info.st_nlink > 1, let metadata = entry.metadata,
              try rawOwner(fd) == fileCreationMarker(token: token, key: key, path: entry.path, info: info),
              try verifyMetadata(metadata, at: destination, symbolicLink: true, inspect: { metadataFD in
                  guard try linkMatches(destination, descriptor: metadataFD, target: target, inode: inode) else {
                      throw Failure.changedTarget
                  }
              }) else { throw Failure.changedTarget }
        var current = stat()
        guard fstat(fd, &current) == 0, current.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
              current.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec,
              current.st_ctimespec.tv_sec == info.st_ctimespec.tv_sec,
              current.st_ctimespec.tv_nsec == info.st_ctimespec.tv_nsec,
              try linkMatches(destination, descriptor: fd, target: target, inode: inode) else { throw Failure.changedTarget }
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = UInt32(ATTR_CMN_MODTIME)
        var modified = current.st_mtimespec
        try writeMetadata { fsetattrlist(fd, &attributes, &modified, MemoryLayout<timespec>.size, 0) }
        guard fstat(fd, &current) == 0, current.st_nlink == 1,
              try linkMatches(destination, descriptor: fd, target: target, inode: inode),
              try verifyMetadata(metadata, at: destination, symbolicLink: true, inspect: { metadataFD in
                  var verified = stat()
                  guard fstat(metadataFD, &verified) == 0, verified.st_nlink == 1,
                        try linkMatches(destination, descriptor: metadataFD, target: target, inode: inode) else {
                      throw Failure.changedTarget
                  }
              }) else { throw Failure.changedTarget }
        try synchronize(fd)
    }

    private static func publishNTFSLinkCompanion(_ privateName: String, in stage: Int32, at destination: URL,
                                                 in parent: Int32, index: Int, device: dev_t) throws -> Data {
        let publicName = "._" + destination.lastPathComponent
        guard let digest = try sidecarProof(stage, name: privateName, device: device, failure: .changedTarget) else {
            throw Failure.changedTarget
        }
        let existing = try sidecarProof(parent, name: publicName, device: device,
                                        failure: .conflict, allowPrivateAlias: true)
        guard existing == nil || existing == digest else { throw Failure.conflict }
        for attempt in 0..<16 {
            let prepared = "link-companion-\(index)-\(attempt)"
            var temporary = stat(), published = stat()
            let hasTemporary = fstatat(stage, prepared, &temporary, AT_SYMLINK_NOFOLLOW) == 0
            if !hasTemporary, errno != ENOENT { throw ioFailure(.changedTarget) }
            let hasPublished = fstatat(parent, publicName, &published, AT_SYMLINK_NOFOLLOW) == 0
            if !hasPublished, errno != ENOENT { throw ioFailure(.changedTarget) }
            if hasPublished {
                guard existing == digest else { throw Failure.conflict }
                if published.st_nlink == 1 { return digest }
                guard hasTemporary, temporary.st_dev == published.st_dev, temporary.st_ino == published.st_ino else {
                    continue
                }
            } else if hasTemporary {
                // A crash can leave an incomplete private clone. Never reuse
                // its name until its complete bytes can be authenticated.
                guard temporary.st_nlink == 1,
                      (try? sidecarProof(stage, name: prepared, device: device, failure: .changedTarget)) == digest else {
                    continue
                }
            } else {
                let input = openat(stage, privateName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard input >= 0 else { throw ioFailure(.changedTarget) }
                defer { close(input) }
                let output = openat(stage, prepared, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                guard output >= 0 else { throw ioFailure(.changedTarget) }
                defer { close(output) }
                guard fcopyfile(input, output, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else {
                    throw ioFailure(.changedTarget)
                }
                try synchronize(output)
                try synchronize(stage)
                guard try sidecarProof(stage, name: prepared, device: device, failure: .changedTarget) == digest,
                      fstat(output, &temporary) == 0 else { throw Failure.changedTarget }
            }
            if !hasPublished {
                guard linkat(stage, prepared, parent, publicName, 0) == 0 else { throw ioFailure(.conflict) }
                try synchronize(parent)
            }
            var current = stat()
            guard fstatat(parent, publicName, &published, AT_SYMLINK_NOFOLLOW) == 0,
                  fstatat(stage, prepared, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  published.st_dev == device, temporary.st_dev == device, current.st_dev == device,
                  temporary.st_ino == current.st_ino, current.st_ino == published.st_ino,
                  try sidecarProof(parent, name: publicName, device: device, failure: .changedTarget,
                                   allowPrivateAlias: true) == digest,
                  unlinkat(stage, prepared, 0) == 0 else { throw Failure.changedTarget }
            try synchronize(stage)
            guard try sidecarProof(parent, name: publicName, device: device, failure: .changedTarget) == digest else {
                throw Failure.changedTarget
            }
            return digest
        }
        throw Failure.changedTarget
    }

    private static func verifyNTFSLinkMetadata(_ expected: Metadata, digest: Data, at url: URL,
                                               opened: Int32, device: dev_t) throws -> Bool {
        let parent = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw ioFailure(.changedTarget) }
        defer { close(parent) }
        guard try sidecarProof(parent, name: "._" + url.lastPathComponent, device: device,
                               failure: .changedTarget) == digest else { return false }
        // The published companion is byte-identical to the metadata checked
        // on the private link. The vnode can still cache that retired name.
        var (observed, _) = try metadata(opened, network: false)
        observed.attributes = expected.attributes
        observed.mode = expected.mode
        return attributesMatch(observed, expected, exactTimestamps: false)
    }

    private static func transferSymbolicLink(_ source: URL, to destination: URL, index: Int, stage: URL,
                                             journal: inout Journal, log: ProgressLog,
                                             fault: (Checkpoint) throws -> Void) throws {
        let entry = journal.entries[index]
        guard let target = entry.symbolicLink, let expected = entry.metadata, let key = journal.creationProofKey else {
            throw Failure.invalidJournal
        }
        let token = Data(journal.id.utf8)
        let ntfs = isFSKitNTFS(destination.deletingLastPathComponent())
        let original = try NativeSymbolicLink(at: source)
        guard original.target == target, try verifyMetadata(expected, at: source, symbolicLink: true, inspect: { fd in
            guard try linkMatches(source, descriptor: fd, target: target, inode: original.inode) else {
                throw Failure.changedSource
            }
        }) else { throw Failure.changedSource }

        let staged = stage.appendingNativePath("symbolic-link-\(index)")
        let stageFD = open(stage.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard stageFD >= 0 else { throw ioFailure(.changedTarget) }
        defer { close(stageFD) }
        let parentFD = open(destination.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parentFD >= 0 else { throw ioFailure(.changedTarget) }
        defer { close(parentFD) }
        var stageInfo = stat(), parentInfo = stat()
        guard fstat(stageFD, &stageInfo) == 0, stageInfo.st_dev == journal.device,
              fstat(parentFD, &parentInfo) == 0, parentInfo.st_dev == journal.device else { throw Failure.changedTarget }

        var privateInfo = stat()
        let exists = fstatat(stageFD, staged.lastPathComponent, &privateInfo, AT_SYMLINK_NOFOLLOW) == 0
        if !exists, errno != ENOENT { throw ioFailure(.changedTarget) }
        if !exists, entry.owned {
            // The private name was already removed after checkpointing publication.
            guard entry.complete else { throw Failure.changedTarget }
            try refreshPublishedExt4LinkCount(destination, entry: entry, target: target, device: journal.device,
                                              token: token, key: key)
            let fd = try openOwnedTarget(destination, entry: entry, device: journal.device, token: token,
                                         targetReadbackFailure: { _ in })
            defer { close(fd) }
            guard try linkMatches(destination, descriptor: fd, target: target, inode: entry.ownedInode) else {
                throw Failure.changedTarget
            }
            return
        }
        if !exists { _ = try original.create(at: staged) }
        let stagedFD = openat(stageFD, staged.lastPathComponent, O_RDONLY | O_SYMLINK | O_CLOEXEC)
        guard stagedFD >= 0 else { throw ioFailure(.changedTarget) }
        defer { close(stagedFD) }
        guard fstat(stagedFD, &privateInfo) == 0, privateInfo.st_dev == journal.device,
              try linkMatches(staged, descriptor: stagedFD, target: target, inode: entry.ownedInode) else {
            throw Failure.changedTarget
        }
        if !exists {
            _ = try applyMetadata(expected, to: stagedFD, network: false, symbolicLink: true)
            guard fstat(stagedFD, &privateInfo) == 0 else { throw ioFailure(.changedTarget) }
            let marker = fileCreationMarker(token: token, key: key, path: entry.path, info: privateInfo)
            let tagged = marker.withUnsafeBytes { fsetxattr(stagedFD, Self.marker, $0.baseAddress, $0.count, 0, XATTR_CREATE) }
            guard tagged == 0 else { throw ioFailure(.unsupported) }
            try synchronize(stagedFD)
            try synchronize(stageFD)
        }
        guard try rawOwner(stagedFD) == fileCreationMarker(token: token, key: key, path: entry.path, info: privateInfo),
              try verifyMetadata(expected, at: staged, symbolicLink: true) else { throw Failure.changedTarget }
        // Some ext4 drivers stop reading short link targets once xattrs
        // spill to a separate block. Do not publish an unreadable inode.
        do {
            guard try linkMatches(staged, descriptor: stagedFD, target: target, inode: privateInfo.st_ino) else {
                throw Failure.changedTarget
            }
        } catch let error as POSIXError where error.code == .EINVAL {
            throw Failure.unsupported
        }
        if !entry.owned {
            if CommanderFileProperties.isLocalExt4(at: stage) {
                // Verify a fresh directory entry too. The original link can
                // still have a cached target even after metadata made the
                // driver's uncached readlink fail.
                let probe = "symbolic-link-check-\(index)"
                var probeInfo = stat()
                if fstatat(stageFD, probe, &probeInfo, AT_SYMLINK_NOFOLLOW) != 0 {
                    guard errno == ENOENT,
                          linkat(stageFD, staged.lastPathComponent, stageFD, probe, 0) == 0 else {
                        throw ioFailure(.changedTarget)
                    }
                }
                guard fstatat(stageFD, probe, &probeInfo, AT_SYMLINK_NOFOLLOW) == 0,
                      probeInfo.st_dev == privateInfo.st_dev, probeInfo.st_ino == privateInfo.st_ino else {
                    throw Failure.changedTarget
                }
                let readable = (try? linkMatches(stage.appendingNativePath(probe), descriptor: stagedFD,
                                                  target: target, inode: privateInfo.st_ino)) == true
                guard unlinkat(stageFD, probe, 0) == 0 else { throw ioFailure(.changedTarget) }
                try synchronize(stageFD)
                guard readable else { throw Failure.unsupported }
            }
            journal.entries[index].owned = true
            journal.entries[index].ownedInode = privateInfo.st_ino
            try log.persist(journal, changed: index)
        }
        // With no AT_SYMLINK_FOLLOW, linkat claims the public name with the
        // actual link inode. The two names are an unambiguous restart proof.
        var publicInfo = stat()
        let publicName = destination.lastPathComponent
        let missing = fstatat(parentFD, publicName, &publicInfo, AT_SYMLINK_NOFOLLOW) != 0
        if missing {
            guard errno == ENOENT, !entry.complete else { throw Failure.changedTarget }
        } else if publicInfo.st_dev != privateInfo.st_dev || publicInfo.st_ino != privateInfo.st_ino {
            throw Failure.conflict
        }
        if ntfs {
            guard !publicName.hasPrefix("._") else { throw Failure.unsupported }
            // Publish the companion first. An observer opening the link
            // can otherwise cause macOS to hide the companion until remount.
            let digest = try publishNTFSLinkCompanion("._" + staged.lastPathComponent, in: stageFD,
                                                       at: destination, in: parentFD,
                                                       index: index, device: journal.device)
            guard entry.linkCompanionDigest == nil || entry.linkCompanionDigest == digest else { throw Failure.changedTarget }
            journal.entries[index].linkCompanionDigest = digest
        }
        if missing {
            guard linkat(stageFD, staged.lastPathComponent, parentFD, publicName, 0) == 0 else {
                let linkError = ioFailure(.conflict)
                let companion = "._" + publicName
                if let digest = journal.entries[index].linkCompanionDigest,
                   (try? sidecarProof(parentFD, name: companion, device: journal.device, failure: .changedTarget)) == digest,
                   unlinkat(parentFD, companion, 0) == 0 {
                    try synchronize(parentFD)
                }
                throw linkError
            }
            try synchronize(parentFD)
        }
        guard try linkMatches(destination, descriptor: stagedFD, target: target, inode: privateInfo.st_ino) else {
            throw Failure.conflict
        }
        if !entry.complete {
            try fault(.taggedUncheckpointedFile)
            journal.entries[index].complete = true
            journal.entries[index].metadataApplied = true
            try log.persist(journal, changed: index)
        }
        guard unlinkat(stageFD, staged.lastPathComponent, 0) == 0 else { throw ioFailure(.changedTarget) }
        try synchronize(stageFD)
        try refreshPublishedExt4LinkCount(destination, entry: journal.entries[index], target: target,
                                          device: journal.device, token: token, key: key)
    }

    private static func transfer(_ stage: URL, stageInfo: stat, journal: inout Journal, log: ProgressLog, earlyExFAT: EarlyExFAT?,
                                 control requestedControl: () -> Control, progress: (Int64) -> Void, fileProgress: (Int, Int) -> Void,
                                 fault: (Checkpoint) throws -> Void, activity: (DurableFileCopy.Activity) -> Void,
                                 allowUnpreservedDates: Bool, allowUnconfirmedPayloadFlush: Bool,
                                 confirmPrivateSMBRecovery: Bool,
                                 targetReadbackFailure: (String) -> Void) throws -> State {
        var retentionCommitted = journal.state == .completed
        // After a lost retention reply, Cancel cannot make the committed move
        // disappear. Verify its exact fate and produce the recovery receipt.
        func control() -> Control { retentionCommitted ? .proceed : requestedControl() }
        func checkControl() throws {
            let command = control()
            if command != .proceed { throw ControlInterruption(command: command) }
        }
        let fileCount = journal.entries.filter { !$0.directory }.count
        var finishedFiles = journal.entries.filter { !$0.directory && $0.complete }.count
        fileProgress(finishedFiles, fileCount)
        let originalSource = URL(fileURLWithPath: journal.source), target = URL(fileURLWithPath: journal.target)
        var source = originalSource
        if journal.move == true, journal.moveProof != nil, SafeFileOperations.exists(quarantine(journal)) {
            // The source rename may have succeeded before the SMB reply or the
            // local checkpoint was lost. Never repeat it onto a new source.
            try verifyMoveRecovery(journal)
            guard !SafeFileOperations.exists(originalSource), let expected = journal.moveProof,
                  try proof(quarantine(journal)) == expected else { throw Failure.changedSource }
            if journal.retainsLoopbackNFSSource, journal.state == .moving {
                try verifyRetainedNFSSource(journal)
            }
            source = quarantine(journal)
            retentionCommitted = true
        }
        guard journal.source.hasPrefix("/"), journal.target.hasPrefix("/"),
              !journal.source.contains("\0"), !journal.target.contains("\0"), source.path != target.path,
              !target.path.hasPrefix(source.path + "/") else { throw Failure.invalidJournal }
        _ = try directory(source.deletingLastPathComponent())
        let hasSymbolicLinks = journal.entries.contains { $0.symbolicLink != nil }
        if hasSymbolicLinks {
            guard journal.move != true, journal.previousProof == nil, journal.creationProofKey != nil,
                  supportsExclusiveLinkCopy(to: target.deletingLastPathComponent()) else {
                throw Failure.invalidJournal
            }
        }
        guard journal.entries.allSatisfy({ entry in
            if let link = entry.symbolicLink {
                return !entry.directory && entry.size == 0 && (1...Int(PATH_MAX)).contains(link.count) &&
                    !link.contains(0) && entry.digest == Data(SHA256.hash(data: link))
            }
            return entry.directory ? (entry.size == 0 && entry.digest == nil) : entry.digest?.count == 32
        }) else { throw Failure.invalidJournal }
        if let expected = journal.sourceVolume {
            guard try volume(originalSource.deletingLastPathComponent(), matching: expected) == expected else {
                throw DurableFileCopy.Failure.sourceVolumeChanged
            }
        }
        journal.device = try verifiedTarget(journal)
        guard journal.state != .cancelled || retentionCommitted else { return .cancelled }
        let smbTarget = journal.targetVolume?.hasPrefix("smb:") == true ||
            (journal.targetVolume == nil && filesystemType(target.deletingLastPathComponent()) == "smbfs")
        let appleDoubleTarget = usesAppleDouble(at: target.deletingLastPathComponent())
        let preparedPublication = usesPreparedFilePublication(journal, at: target.deletingLastPathComponent())
        let command = control()
        if command != .proceed {
            journal.state = command == .cancel ? .cancelled : .paused
            try log.persist(journal); return journal.state
        }
        // The recognized original may be remounted read-only. Retain its
        // verified destination and distinguish write protection from edits.
        if journal.move == true, !retentionCommitted,
           CommanderFileProperties.isReadOnlyFileSystem(at: originalSource.deletingLastPathComponent()) {
            throw POSIXError(.EROFS)
        }
        let token = Data(journal.id.utf8)
        let targetParent = target.deletingLastPathComponent()
        if isExFAT(targetParent),
           target.lastPathComponent.utf16.count > exFATMetadataNameLimit ||
           journal.entries.contains(where: { ($0.path as NSString).lastPathComponent.utf16.count > exFATMetadataNameLimit }) {
            // Journals from earlier versions may include an unrepresentable member.
            // Cancellation can still reconcile their existing payload separately.
            throw Failure.exFATNameTooLong
        }
        let loopbackTarget = isLoopbackNFS(targetParent)
        let requiresMetadataProof = journal.privateExFATJournalParent != nil || loopbackTarget ||
            (journal.hasLoopbackNFSSource && filesystemType(targetParent) == "apfs")
        if journal.backupReady == true, requiresMetadataProof {
            if journal.privateExFATJournalParent != nil { close(try openTargetRecovery(journal, create: false)) }
            guard try replacementFingerprint(replacementBackup(journal, stage: stage), journal: journal, checkCancellation: checkControl)
                    == journal.previousMetadataProof else { throw Failure.changedTarget }
        }
        if let previous = journal.previousProof, journal.backupReady != true {
            let separateRecovery = journal.privateExFATJournalParent != nil
            guard separateRecovery || stageInfo.st_dev == journal.device else { throw Failure.unsafePath }
            let recovery = separateRecovery ? try openTargetRecovery(journal, create: true) : -1
            defer { if recovery >= 0 { close(recovery) } }
            let backup = replacementBackup(journal, stage: stage)
            var info = stat()
            if lstat(backup.path, &info) == 0 {
                guard journal.state == .backingUp, try proof(backup) == previous,
                      lstat(target.path, &info) != 0, errno == ENOENT else { throw Failure.changedTarget }
                if journal.previousNFSModified != nil {
                    try verifyRetainedNFSReplacement(backup, journal: journal)
                } else if requiresMetadataProof {
                    guard try rootFingerprint(backup) == journal.previousMetadataProof else { throw Failure.changedTarget }
                }
            } else {
                guard errno == ENOENT, try proof(target) == previous else { throw Failure.changedTarget }
                if appleDoubleTarget { try verifyCompanionName(for: target) }
                let claim = open(target.path, O_RDONLY | O_NOFOLLOW)
                guard claim >= 0 else { throw Failure.changedTarget }
                defer { close(claim) }
                if smbTarget && requiresMetadataProof {
                    var opened = stat()
                    guard fstat(claim, &opened) == 0 else { throw ioFailure(.changedTarget) }
                    // Some SMB servers let us set a claim on a directory
                    // but refuse to remove it. Check its metadata before
                    // setting the claim as well as afterwards.
                    if opened.st_mode & S_IFMT == S_IFDIR {
                        guard try rootFingerprint(target) == journal.previousMetadataProof else {
                            throw Failure.changedTarget
                        }
                    }
                }
                // Competing OpenCommander replacements cannot both claim it.
                let claimName = replaceClaim
                let result = token.withUnsafeBytes { fsetxattr(claim, claimName, $0.baseAddress, $0.count, 0, XATTR_CREATE) }
                if result != 0 {
                    var bytes = [UInt8](repeating: 0, count: 128)
                    let n = fgetxattr(claim, claimName, &bytes, bytes.count, 0, 0)
                    guard n == token.count, Data(bytes.prefix(max(0, n))) == token else { throw Failure.conflict }
                }
                do {
                    if let alias = journal.smbReplacementAlias {
                        let aliasPath = targetParent.appendingNativePath(alias)
                        var bytes = [UInt8](repeating: 0, count: 128)
                        let count = getxattr(aliasPath.path, claimName, &bytes, bytes.count, 0, XATTR_NOFOLLOW)
                        guard count == token.count, Data(bytes.prefix(count)) == token else { throw Failure.changedTarget }
                    }
                    guard try proof(target) == previous else { throw Failure.changedTarget }
                    if journal.previousNFSModified != nil, separateRecovery {
                        journal.previousNFSClaimProvenance = try verifiedClaimProvenance(target, descriptor: claim,
                            journal: journal, checkCancellation: checkControl)
                    } else if requiresMetadataProof {
                        guard try rootFingerprint(target) == journal.previousMetadataProof else { throw Failure.changedTarget }
                    }
                } catch {
                    // The target has not moved. Release only the claim just
                    // installed on this handle, never a recovered claim or a
                    // claim associated with a potentially committed rename.
                    if result == 0 {
                        var bytes = [UInt8](repeating: 0, count: 128)
                        let count = fgetxattr(claim, claimName, &bytes, bytes.count, 0, 0)
                        if count == token.count, Data(bytes.prefix(count)) == token,
                           fremovexattr(claim, claimName, 0) == 0 {
                            try? synchronize(claim)
                        }
                    }
                    throw error
                }
                journal.state = .backingUp; try log.persist(journal)
                // Only this locked journal owns this fresh private name. It is
                // not the unsafe public-name Foundation fallback rejected above.
                if separateRecovery {
                    var occupied = stat()
                    guard try owner(recovery) == token,
                          fstatat(recovery, backup.lastPathComponent, &occupied, AT_SYMLINK_NOFOLLOW) != 0,
                          errno == ENOENT else { throw Failure.changedTarget }
                    let retained: Int32
                    if isLoopbackNFS(targetParent) {
                        // Darwin's NFS rename may also relocate an AppleDouble
                        // file. The private backup path is bound to its open
                        // directory before passing it to the pathname API.
                        let recoveryPath = backup.deletingLastPathComponent()
                        var opened = stat(), named = stat()
                        guard fstat(recovery, &opened) == 0, lstat(recoveryPath.path, &named) == 0,
                              opened.st_dev == named.st_dev, opened.st_ino == named.st_ino,
                              try verifiedTarget(journal) == journal.device,
                              fstatat(recovery, nfsSidecarName(backup), &occupied, AT_SYMLINK_NOFOLLOW) != 0,
                              errno == ENOENT else { throw Failure.changedTarget }
                        retained = rename(target.path, backup.path)
                    } else if isExFAT(targetParent) || isSMB(targetParent) {
                        retained = renameat(AT_FDCWD, target.path, recovery, backup.lastPathComponent)
                    } else {
                        retained = renameatx_np(AT_FDCWD, target.path, recovery, backup.lastPathComponent, UInt32(RENAME_EXCL))
                    }
                    guard retained == 0 else {
                        if smbTarget, errno == EDEVERR { throw Failure.smbReplacementRefused }
                        throw ioFailure(.changedTarget)
                    }
                    try synchronize(recovery)
                } else {
                    if rename(target.path, backup.path) != 0 {
                        let code = errno
                        if smbTarget, code == EDEVERR { throw Failure.smbReplacementRefused }
                        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
                    }
                }
                if !separateRecovery { try fault(.retainedPrevious) }
                guard try proof(backup) == previous else { throw Failure.changedTarget }
                if journal.previousNFSModified != nil {
                    try verifyRetainedNFSReplacement(backup, journal: journal)
                } else if requiresMetadataProof {
                    guard try rootFingerprint(backup) == journal.previousMetadataProof else { throw Failure.changedTarget }
                }
                let parentFD = open(target.deletingLastPathComponent().path, O_RDONLY | O_NOFOLLOW)
                guard parentFD >= 0 else { throw Failure.changedTarget }
                defer { close(parentFD) }
                try synchronize(parentFD)
                if separateRecovery { try fault(.retainedPrevious) }
            }
            if journal.previousNFSModified != nil {
                for directory in [stage, target.deletingLastPathComponent()] {
                    let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard descriptor >= 0 else { throw ioFailure(.changedTarget) }
                    defer { close(descriptor) }
                    try synchronize(descriptor)
                }
            }
            journal.backupReady = true; journal.state = .ready; try log.persist(journal)
        }
        var total: Int64 = 0
        func flushOwnedFile(_ fd: Int32, beforeFlush: () throws -> Void = {}) throws -> Bool {
            do {
                try beforeFlush()
                try synchronize(fd)
                return true
            } catch let error as POSIXError where allowUnconfirmedPayloadFlush && journal.permitsUnconfirmedPayloadFlush &&
                [.ENOTSUP, .EOPNOTSUPP, .ENOSYS].contains(error.code) {
                // The journal itself still requires a confirmed flush.
                if journal.payloadFlushUnconfirmed != true {
                    journal.payloadFlushUnconfirmed = true
                    try log.persist(journal)
                }
                return false
            }
        }
        // On resume, present previously completed files as one recheck.
        // Incomplete files keep their own prefix and byte-verification detail.
        let fastTree = journal.streamlinedNTFS == true && journal.directTreeClaims == true &&
            journal.move != true && journal.previousProof == nil && journal.entries.first?.directory == true &&
            isFSKitNTFS(target.deletingLastPathComponent()) && filesystemType(source.deletingLastPathComponent()) == "apfs"
        let localLabels = journal.localLabelCandidate && isExFAT(source.deletingLastPathComponent()) &&
            filesystemType(target.deletingLastPathComponent()) == "apfs"
        let savedFileCount = Int64(finishedFiles)
        var recheckingSavedFiles = false
        // A single file is checked through its open target, the source, and
        // the reopened target path. Keep those reads on one Details meter.
        let singleSize = journal.entries.count == 1 && !journal.entries[0].directory ? journal.entries[0].size : 0
        let singleVerificationTotal = (1...(Int64.max / 3)).contains(singleSize) ? singleSize * 3 : nil
        var recheckedFiles: Int64 = 0
        func reportRecheckedFiles() {
            activity(.init(phase: .verifying, done: recheckedFiles, total: savedFileCount, countsEntries: true))
        }
        for index in journal.entries.indices {
            try checkControl()
            var entry = journal.entries[index]
            let recheckingSavedFile = fileCount > 1 && entry.complete && !entry.directory
            if !entry.directory {
                if recheckingSavedFile && !recheckingSavedFiles { reportRecheckedFiles() }
                recheckingSavedFiles = recheckingSavedFile
            }
            func reportLeaf(_ value: DurableFileCopy.Activity) {
                if !recheckingSavedFile { activity(value) }
            }
            let origin = entry.sourcePath.isEmpty ? source : source.appendingPathComponent(entry.sourcePath, isDirectory: entry.directory)
            let destination = entry.path.isEmpty ? target : target.appendingPathComponent(entry.path, isDirectory: entry.directory)
            _ = try directory(destination.deletingLastPathComponent())
            if entry.symbolicLink != nil {
                try checkControl()
                try transferSymbolicLink(origin, to: destination, index: index, stage: stage,
                                         journal: &journal, log: log, fault: fault)
                if !entry.complete { finishedFiles += 1; fileProgress(finishedFiles, fileCount) }
                continue
            }
            // Only a leaf that can still be written needs a separate source
            // proof before opening the target. A completed leaf is opened
            // read-only and its paired read and final digests still run below.
            if !entry.directory && !entry.complete {
                guard try sourceDigest(origin, check: checkControl, progress: { done, total in
                    activity(.init(phase: .verifying, done: done, total: total))
                    if done > 0 { try fault(.readSourceBlock) }
                }) == entry.digest else { throw Failure.changedSource }
            }
            let initialCommand = control()
            if initialCommand != .proceed {
                journal.state = initialCommand == .cancel ? .cancelled : .paused
                try log.persist(journal); return journal.state
            }
            let fd: Int32
            var recoveringCreation = false
            if appleDoubleTarget, !entry.complete || entry.metadataApplied != true {
                if !entry.directory, destination.lastPathComponent.hasPrefix("._") { throw Failure.unsupported }
                try verifyCompanionName(for: destination)
            }
            if preparedPublication, !entry.directory, !entry.complete, entry.offset == 0,
               journal.directTreeClaims != true || entry.preparedBytes != nil {
                try publishPreparedFile(at: destination, stage: stage, stageInfo: stageInfo, index: index,
                                        journal: &journal, log: log, fault: fault)
                entry = journal.entries[index]
            }
            if entry.owned {
                fd = open(destination.path, (entry.directory || entry.complete ? O_RDONLY : O_RDWR) | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            } else {
                if entry.directory {
                    guard mkdir(destination.path, 0o700) == 0 else { throw ioFailure(.conflict) }
                    fd = open(destination.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                } else if let prefix = try earlyExFAT?.publish(destination, job: journal.id, index: index) {
                    fd = prefix
                } else {
                    let fresh = open(destination.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
                    if fresh < 0 && errno == EEXIST && journal.creationProofKey != nil {
                        fd = open(destination.path, O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                        recoveringCreation = true
                    } else { fd = fresh }
                }
            }
            guard fd >= 0 else { throw ioFailure(.conflict) }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw ioFailure(.changedTarget) }
            guard info.st_dev == journal.device,
                  info.st_mode & S_IFMT == (entry.directory ? S_IFDIR : S_IFREG),
                  entry.directory || info.st_nlink == 1 else { throw recoveringCreation ? Failure.conflict : Failure.changedTarget }
            if preparedPublication, !entry.directory, let inode = entry.ownedInode, info.st_ino != inode {
                throw Failure.changedTarget
            }
            if !entry.owned {
                let newMarker: Data
                if !entry.directory, let key = journal.creationProofKey {
                    newMarker = fileCreationMarker(token: token, key: key, path: entry.path, info: info)
                } else { newMarker = token }
                if recoveringCreation {
                    // A crash can leave an empty file bearing its creation
                    // proof before the journal has recorded the inode.
                    guard info.st_size == 0 else { throw Failure.conflict }
                    do {
                        guard try rawOwner(fd) == newMarker else { throw Failure.conflict }
                    } catch Failure.changedTarget { throw Failure.conflict }
                    var named = stat()
                    guard lstat(destination.path, &named) == 0 else { throw ioFailure(.conflict) }
                    guard named.st_ino == info.st_ino, named.st_dev == info.st_dev, named.st_nlink == 1 else {
                        throw Failure.conflict
                    }
                } else {
                    let tagged = newMarker.withUnsafeBytes { fsetxattr(fd, marker, $0.baseAddress, $0.count, 0, XATTR_CREATE) }
                    guard tagged == 0 else { throw ownershipClaimError(errno, loopbackNFS: loopbackTarget) }
                }
                if entry.directory { try synchronize(fd) }
                else {
                    _ = try flushOwnedFile(fd)
                    try fault(.taggedUncheckpointedFile)
                }
                journal.entries[index].owned = true
                journal.entries[index].ownedInode = info.st_ino
                try log.persist(journal, changed: index)
            }
            try verifyTargetOwner(fd, at: destination, entry: journal.entries[index], token: token,
                                  targetReadbackFailure: targetReadbackFailure)
            if entry.directory {
                if !entry.complete {
                    journal.entries[index].complete = true
                    try log.persist(journal, changed: index)
                }
                continue
            }
            let uncachedSMBPayload = try useUncachedSMBPayload(fd, size: entry.size, smb: smbTarget)
            let input = open(origin.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard input >= 0 else { throw ioFailure(.changedSource) }
            defer { close(input) }
            var inputInfo = stat()
            guard fstat(input, &inputInfo) == 0 else { throw ioFailure(.changedSource) }
            guard inputInfo.st_mode & S_IFMT == S_IFREG, inputInfo.st_size == entry.size else { throw Failure.changedSource }
            try useUncachedSMBSource(input, size: inputInfo.st_size)
            guard (0...entry.size).contains(info.st_size) else { throw Failure.changedTarget }
            let shortenedCheckpoint = info.st_size < entry.offset
            if shortenedCheckpoint {
                // An SMB server can lose a flushed suffix on a reconnect. Only
                // the original authenticated, incomplete target can be repaired.
                guard journal.targetVolume?.hasPrefix("smb:") == true, !entry.complete,
                      journal.state == .paused || journal.state == .copying,
                      entry.ownedInode == info.st_ino, let key = journal.creationProofKey,
                      try rawOwner(fd) == fileCreationMarker(token: token, key: key, path: entry.path, info: info)
                else { throw Failure.changedTarget }
            }
            // Revalidate all existing bytes, including an uncheckpointed last block.
            var offset: Int64 = 0
            // Keep recovery on the original block size and proof path.
            let fresh = fastTree && !entry.owned && !entry.complete && entry.preparedBytes == nil &&
                !recoveringCreation && info.st_size == 0 && entry.offset == 0
            let blockLimit = (fresh ? 4 : 1) * 1024 * 1024
            var buffer = [UInt8](repeating: 0, count: max(1, min(Int(entry.size), blockLimit))), other = buffer
            var inputDigest = SHA256()
            var verifiedSavedTargetOnServer = false
            if info.st_size > 0 { reportLeaf(.init(phase: .checkingPartial, total: info.st_size)) }
            while offset < info.st_size {
                // A restart can need to read gigabytes of existing output.
                // Stop at a verified block boundary without discarding bytes
                // or treating the unverified remainder as write authority.
                let command = control()
                if command != .proceed {
                    journal.state = command == .cancel ? .cancelled : .paused
                    try log.persist(journal); return journal.state
                }
                let wanted = min(buffer.count, Int(info.st_size - offset))
                do {
                    try readExactBlock(input, into: &buffer, count: wanted, offset: off_t(offset), shortRead: .changedSource)
                    do {
                        try readExactBlock(fd, into: &other, count: wanted, offset: off_t(offset), shortRead: .changedTarget)
                    } catch let error as POSIXError where error.code == .EIO {
                        guard let verified = try verifyCompletedMountedFile(fd, url: destination, entry: entry, check: checkControl) else {
                            throw error
                        }
                        guard verified else { throw Failure.changedTarget }
                        // This file was already complete. The hash proves all
                        // target bytes. Re-read the source independently below.
                        offset = entry.size
                        verifiedSavedTargetOnServer = true
                        reportLeaf(.init(phase: .checkingPartial, done: offset, total: info.st_size))
                        break
                    }
                    try verifyReadback(buffer, other, count: wanted)
                } catch Failure.changedTarget {
                    // A paired mismatch alone cannot tell which file differs
                    // from the journal, especially after resuming a full leaf.
                    guard try sourceDigest(input, check: checkControl, progress: { _, _ in }) == entry.digest else {
                        throw Failure.changedSource
                    }
                    do {
                        try verifyExistingBlock(source: input, target: fd, sourceBuffer: &buffer, targetBuffer: &other,
                                                count: wanted, offset: off_t(offset))
                    } catch Failure.changedTarget {
                        if info.st_size == entry.size, try targetContentsMatch(fd, entry: entry, check: checkControl) {
                            // The complete destination still matches, so
                            // preserve both files on contradictory reads.
                            throw POSIXError(.EIO)
                        }
                        targetReadbackFailure(entry.path)
                        throw Failure.changedTarget
                    }
                }
                buffer.withUnsafeBytes { inputDigest.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0.prefix(wanted))) }
                offset += Int64(wanted)
                reportLeaf(.init(phase: .checkingPartial, done: offset, total: info.st_size))
                try fault(.verifiedExistingBytes)
            }
            if shortenedCheckpoint {
                try checkControl()
                var current = stat()
                guard lstat(destination.path, &current) == 0 else { throw ioFailure(.changedTarget) }
                guard current.st_dev == info.st_dev, current.st_ino == info.st_ino,
                      current.st_mode & S_IFMT == S_IFREG, current.st_nlink == 1, current.st_size == offset,
                      current.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
                      current.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec else { throw Failure.changedTarget }
                journal.entries[index].offset = offset
                try log.persist(journal, changed: index, rewoundCheckpoint: true)
                progress(total + offset)
            }
            if !entry.complete {
                activity(.init(phase: .copying))
                journal.state = .copying
            }
            var finalBlockPending = false
            while offset < entry.size {
                let command = control()
                if command != .proceed {
                    journal.state = command == .cancel ? .cancelled : .paused
                    try log.persist(journal); return journal.state
                }
                // An existing target could have gained another pathname since
                // it was opened. Never extend a file visible through an alias.
                guard fstat(fd, &info) == 0 else { throw ioFailure(.changedTarget) }
                guard info.st_nlink == 1 else { throw Failure.changedTarget }
                try verifyTargetOwner(fd, at: destination, entry: entry, token: token,
                                      targetReadbackFailure: targetReadbackFailure)
                let wanted = min(buffer.count, Int(entry.size - offset))
                try readExactBlock(input, into: &buffer, count: wanted, offset: off_t(offset), shortRead: .changedSource)
                try buffer.withUnsafeBytes { bytes in
                    let block = UnsafeRawBufferPointer(rebasing: bytes.prefix(wanted))
                    inputDigest.update(bufferPointer: block)
                    try writeAll(fd, bytes: block, offset: off_t(offset))
                }
                let flushed = try flushOwnedFile(fd, beforeFlush: { try fault(.flushingTargetPayload) })
                if uncachedSMBPayload || !flushed {
                    do {
                        try readExactBlock(fd, into: &other, count: wanted, offset: off_t(offset), shortRead: .changedTarget)
                        try verifyReadback(buffer, other, count: wanted)
                    } catch Failure.changedTarget {
                        targetReadbackFailure(entry.path)
                        throw Failure.changedTarget
                    }
                }
                try fault(.wroteUncheckpointedBytes)
                offset += Int64(wanted); journal.entries[index].offset = offset
                finalBlockPending = offset == entry.size
                if !finalBlockPending { try log.persist(journal, changed: index) }
                progress(total + offset)
            }
            reportLeaf(.init(phase: .verifying, total: singleVerificationTotal ?? entry.size))
            do {
                // Compare the data actually read for copying, even if a later
                // reread of the source would match the original manifest again.
                guard verifiedSavedTargetOnServer || Data(inputDigest.finalize()) == entry.digest else { throw Failure.changedSource }
                // A completed exFAT leaf has just been compared block by block
                // with its owned APFS target and hashed against the saved digest.
                // Keep the path check and final target hash, without a second
                // source pass. Partial leaves and server fallback stay strict.
                let pairedLocalRead = localLabels && recheckingSavedFile && info.st_size == entry.size &&
                    !verifiedSavedTargetOnServer && entry.offset == entry.size
                if (fresh || pairedLocalRead) && journal.payloadFlushUnconfirmed != true {
                    // The copy stream matched the manifest. Check that the path
                    // still names the same unchanged source. All targets are
                    // reopened and hashed below before metadata or success.
                    var current = stat()
                    guard lstat(origin.path, &current) == 0 else { throw ioFailure(.changedSource) }
                    guard current.st_dev == inputInfo.st_dev, current.st_ino == inputInfo.st_ino,
                          current.st_size == inputInfo.st_size,
                          current.st_mtimespec.tv_sec == inputInfo.st_mtimespec.tv_sec,
                          current.st_mtimespec.tv_nsec == inputInfo.st_mtimespec.tv_nsec,
                          current.st_ctimespec.tv_sec == inputInfo.st_ctimespec.tv_sec,
                          current.st_ctimespec.tv_nsec == inputInfo.st_ctimespec.tv_nsec else { throw Failure.changedSource }
                } else {
                    guard try targetContentsMatch(fd, entry: entry, mountedPath: destination, check: checkControl, progress: {
                              reportLeaf(.init(phase: .verifying, done: $0, total: singleVerificationTotal ?? entry.size))
                              try fault(.readDestinationBlock)
                          }) else {
                        targetReadbackFailure(entry.path)
                        throw Failure.changedTarget
                    }
                    guard try sourceDigest(origin, check: checkControl, progress: {
                        let done = singleVerificationTotal == nil ? $0 : entry.size + min($0, entry.size)
                        reportLeaf(.init(phase: .verifying, done: done, total: singleVerificationTotal ?? $1))
                    }) == entry.digest else { throw Failure.changedSource }
                }
            } catch {
                // Retain the synced offset on interruption. On success the
                // completion record will save it together with verification.
                if finalBlockPending { try log.persist(journal, changed: index) }
                throw error
            }
            // The last block can already be present after a crash before its
            // progress record. Its complete verified prefix is authoritative;
            // there need not be another write to advance the saved offset.
            total += entry.size
            if recheckingSavedFile {
                recheckedFiles += 1
                reportRecheckedFiles()
            }
            if !entry.complete {
                journal.entries[index].offset = entry.size
                journal.entries[index].complete = true
                try log.persist(journal, changed: index, batchCompletion: fresh && journal.payloadFlushUnconfirmed != true)
                finishedFiles += 1
                fileProgress(finishedFiles, fileCount)
            }
        }
        // A pathname may have been replaced while its descriptor was open.
        // Re-open each target without following links; also reject extra items.
        let children = plannedChildren(journal.entries)
        let sourceChildren = journal.entries.contains { $0.originalPath != nil } ? plannedChildren(journal.entries, sourceNames: true) : children
        let verificationBytes = total
        let verificationTotal = singleVerificationTotal ?? verificationBytes
        var verifiedBytes: Int64 = singleVerificationTotal == nil ? 0 : singleSize * 2
        activity(.init(phase: .verifying, done: verifiedBytes, total: verificationTotal))
        for entry in journal.entries {
            try checkControl()
            if entry.directory {
                activity(.init(phase: .verifying, done: verifiedBytes, total: verificationTotal,
                               directoryCheck: .init(side: .destination, relativePath: entry.path)))
            }
            let destination = entry.path.isEmpty ? target : target.appendingPathComponent(entry.path, isDirectory: entry.directory)
            let fd = try openOwnedTarget(destination, entry: entry, device: journal.device, token: token,
                                         targetReadbackFailure: targetReadbackFailure)
            defer { close(fd) }
            if entry.directory {
                let expected = children[entry.path] ?? []
                try verifyTargetChildren(destination, fd: fd, expected: expected, smb: smbTarget, checkCancellation: checkControl)
                try checkControl()
                activity(.init(phase: .verifying, done: verifiedBytes, total: verificationTotal,
                               directoryCheck: .init(side: .source, relativePath: entry.path)))
                let original = entry.sourcePath.isEmpty ? source : source.appendingPathComponent(entry.sourcePath, isDirectory: entry.directory)
                let names = try NativeDirectoryContents.children(of: original, check: checkControl).map(\.lastPathComponent)
                guard Set(names) == (sourceChildren[entry.sourcePath] ?? []) else { throw Failure.changedSource }
                activity(.init(phase: .verifying, done: verifiedBytes, total: verificationTotal))
            } else {
                _ = try useUncachedSMBPayload(fd, size: entry.size, smb: smbTarget)
                guard try targetContentsMatch(fd, entry: entry, mountedPath: destination, check: checkControl, progress: { done in
                    activity(.init(phase: .verifying, done: verifiedBytes + done, total: verificationTotal))
                }) else {
                    targetReadbackFailure(entry.path)
                    throw Failure.changedTarget
                }
                verifiedBytes += entry.size
            }
        }
        // Children first: creating children changes their parent's modification date.
        let metadataTotal = Int64(journal.entries.lazy.filter { $0.metadata != nil }.count)
        var metadataChecked: Int64 = 0
        activity(.init(phase: .verifying, total: metadataTotal, countsEntries: true))
        for index in journal.entries.indices.reversed() {
            let entry = journal.entries[index]
            guard entry.symbolicLink == nil else {
                metadataChecked += 1
                activity(.init(phase: .verifying, done: metadataChecked, total: metadataTotal, countsEntries: true))
                continue
            }
            guard let expected = entry.metadata else { continue } // legacy byte-only journals
            let origin = entry.sourcePath.isEmpty ? source : source.appendingPathComponent(entry.sourcePath, isDirectory: entry.directory)
            let sourceMatches: Bool
            if confirmPrivateSMBRecovery, !entry.path.isEmpty, let digest = entry.digest {
                sourceMatches = try verifyPrivateSMBRecoveryMetadata(expected, at: origin, digest: digest,
                                                                      check: checkControl)
            } else {
                sourceMatches = try verifyMetadata(expected, at: origin, control: control)
            }
            guard sourceMatches else { throw Failure.changedSource }
            let destination = entry.path.isEmpty ? target : target.appendingPathComponent(entry.path, isDirectory: entry.directory)
            let fd = try openOwnedTarget(destination, entry: entry, device: journal.device, token: token,
                                         targetReadbackFailure: targetReadbackFailure)
            defer { close(fd) }
            if entry.metadataApplied == true {
                guard let published = entry.targetMetadata,
                      try verifyMetadata(published, at: destination, control: control) else { throw Failure.changedTarget }
            } else {
                let network = isSMB(destination)
                let (current, exactTimestamps) = try metadata(fd, network: network)
                let permitDateFallback = allowUnpreservedDates && journal.move != true && journal.previousProof == nil &&
                    (network || isNFSVolumeToken(journal.targetVolume))
                var unsupportedDates = false
                if !attributesMatch(current, expected, exactTimestamps: exactTimestamps) {
                    if appleDoubleTarget { try verifyCompanionName(for: destination) }
                    unsupportedDates = try applyMetadata(expected, to: fd, network: network,
                                                         allowUnsupportedDates: permitDateFallback,
                                                         beforeDates: { try fault(.writingTargetDates) },
                                                         flush: { descriptor in
                                                             if entry.directory { try synchronize(descriptor) }
                                                             else { _ = try flushOwnedFile(descriptor) }
                                                         })
                }
                // macOS can attach provenance when the new NTFS name is
                // claimed. Preserve that exact additional attribute on the
                // owned target and verify it on every subsequent check.
                var targetExpected = expected
                if localLabels {
                    journal.entries[index].recordLocalLabels(current.attributes)
                    targetExpected = journal.entries[index].targetMetadata ?? expected
                }
                if journal.directTreeClaims == true, journal.move != true, journal.previousProof == nil,
                   journal.targetVolume?.hasPrefix("ntfs:") == true, expected.attributes[provenanceAttribute] == nil,
                   let added = current.attributes[provenanceAttribute], (1...64).contains(added.count) {
                    targetExpected.attributes[provenanceAttribute] = added
                    journal.entries[index].targetProvenance = added
                }
                if try unsupportedDates || !verifyMetadata(targetExpected, at: destination, control: control) {
                    // Some NFS exports acknowledge a date update but keep
                    // unchanged or quantized dates. Verify all other fields.
                    guard permitDateFallback else { throw Failure.unsupported }
                    let (observed, exact) = try metadata(fd, network: network)
                    let dates = TargetDates(observed)
                    var published = expected
                    dates.apply(to: &published)
                    let before = TargetDates(current)
                    guard dates.isValid,
                          (unsupportedDates && dates == before) ||
                            (!network && dates.matchesNFSFallback(before: before, requested: TargetDates(expected))),
                          attributesMatch(observed, published, exactTimestamps: exact),
                          try verifyMetadata(published, at: destination, control: control) else { throw Failure.unsupported }
                    journal.entries[index].observedTargetDates = dates
                }
            }
            journal.entries[index].metadataApplied = true
            try log.persist(journal, changed: index, batchCompletion: fastTree && !entry.directory &&
                entry.symbolicLink == nil && journal.payloadFlushUnconfirmed != true)
            metadataChecked += 1
            activity(.init(phase: .verifying, done: metadataChecked, total: metadataTotal, countsEntries: true))
        }
        if journal.move == true, source == originalSource {
            let command = control()
            if command != .proceed {
                journal.state = command == .cancel ? .cancelled : .paused
                try log.persist(journal); return journal.state
            }
            // SMB can return another canonical spelling of the same name.
            // Keep the literal proof for the source journal and rollback.
            let canonicalNames = smbTarget || journal.sourceVolume?.hasPrefix("smb:") == true
            let sourceContent = try contentProof(source, canonicalNames: canonicalNames, check: checkControl)
            let expected = sourceContent.literal
            guard try sourceContent.matches(contentProof(target, canonicalNames: canonicalNames, check: checkControl)) else {
                throw Failure.changedTarget
            }
            let retained = quarantine(journal), root = retained.deletingLastPathComponent()
            let sourceParent = source.deletingLastPathComponent()
            let exFATSource = journal.privateExFATJournalParent != nil && isExFAT(sourceParent)
            let retainOnNTFS = journal.ntfsSourceRetention == true
            let externalSource = exFATSource || journal.retainsSMBSourceForExFAT ||
                journal.retainsLoopbackNFSSource || retainOnNTFS
            if journal.quarantineCreated != true {
                guard mkdir(root.path, 0o700) == 0 else { throw Failure.conflict }
                if externalSource {
                    let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard fd >= 0 else { throw ioFailure(.changedSource) }
                    defer { close(fd) }
                    if journal.retainsLoopbackNFSSource || retainOnNTFS {
                        var opened = stat()
                        guard fstat(fd, &opened) == 0, opened.st_dev == (try directory(sourceParent)).st_dev,
                              privateDirectory(opened, at: root),
                              try volume(sourceParent, matching: journal.sourceVolume) == journal.sourceVolume else {
                            throw Failure.changedSource
                        }
                    }
                    let tagged = token.withUnsafeBytes { fsetxattr(fd, marker, $0.baseAddress, $0.count, 0, XATTR_CREATE) }
                    guard tagged == 0 else { throw ioFailure(.unsupported) }
                    try synchronize(fd)
                }
                journal.quarantineCreated = true; try log.persist(journal)
            }
            let info = try directory(root)
            try verifyMoveRecovery(journal)
            guard exFATSource || privateDirectory(info, at: root) else { throw Failure.conflict }
            // Listing the recovery folder on Darwin NFS can leave an
            // AppleDouble file at the old name after a successful rename.
            // The locked NFS path checks the two exact names below.
            if !journal.retainsLoopbackNFSSource,
               try !NativeDirectoryContents.children(of: root).isEmpty { throw Failure.conflict }
            journal.moveProof = expected; journal.state = .moving; try log.persist(journal)
            let requiresBoundRetention = journal.privateExFATJournalParent != nil || journal.retainsLoopbackNFSSource || retainOnNTFS
            try fault(.willRetainSource)
            activity(.init(phase: .moving))
            try checkControl()
            let parent = source.deletingLastPathComponent()
            guard try volume(parent, matching: journal.sourceVolume) == journal.sourceVolume,
                  try proof(source, check: checkControl) == expected else { throw Failure.changedSource }
            guard try verifiedTarget(journal) == journal.device,
                  try sourceContent.matches(contentProof(target, canonicalNames: canonicalNames, check: checkControl))
            else { throw Failure.changedTarget }
            try checkControl()
            // Content alone cannot authorize retiring a source whose tags,
            // permissions or dates changed after the metadata pass.
            for entry in journal.entries {
                guard let attributes = entry.metadata else { continue } // Legacy byte-only journals.
                let original = entry.sourcePath.isEmpty ? source : source.appendingPathComponent(entry.sourcePath, isDirectory: entry.directory)
                let published = entry.path.isEmpty ? target : target.appendingPathComponent(entry.path, isDirectory: entry.directory)
                guard try verifyMetadata(attributes, at: original, control: control) else { throw Failure.changedSource }
                guard try verifyMetadata(attributes, at: published, control: control) else { throw Failure.changedTarget }
            }
            try checkControl()
            // Only a fresh private name, never a public overwriting rename.
            if requiresBoundRetention {
                if externalSource {
                    let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard fd >= 0 else { throw ioFailure(.changedSource) }
                    defer { close(fd) }
                    var opened = stat(), occupied = stat()
                    let parentInfo = try directory(parent)
                    guard fstat(fd, &opened) == 0, opened.st_dev == parentInfo.st_dev,
                          exFATSource || privateDirectory(opened, at: root),
                          try owner(fd) == token,
                          fstatat(fd, retained.lastPathComponent, &occupied, AT_SYMLINK_NOFOLLOW) != 0,
                          errno == ENOENT else { throw Failure.changedSource }
                    let renamed: Int32
                    if journal.retainsLoopbackNFSSource {
                        var current = stat()
                        guard lstat(root.path, &current) == 0, current.st_dev == opened.st_dev,
                              current.st_ino == opened.st_ino,
                              fstatat(fd, nfsSidecarName(retained), &occupied, AT_SYMLINK_NOFOLLOW) != 0,
                              errno == ENOENT else { throw Failure.changedSource }
                        let sourceDirectory = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                        guard sourceDirectory >= 0 else { throw ioFailure(.changedSource) }
                        defer { close(sourceDirectory) }
                        let sidecar = try nfsSidecarProof(sourceDirectory, name: nfsSidecarName(source), device: opened.st_dev)
                        guard journal.moveSidecarProof == nil || journal.moveSidecarProof == sidecar else { throw Failure.changedSource }
                        journal.moveSidecarProof = sidecar
                        try log.persist(journal)
                        renamed = rename(source.path, retained.path)
                    } else if retainOnNTFS {
                        let sourceDirectory = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                        guard sourceDirectory >= 0 else { throw ioFailure(.changedSource) }
                        defer { close(sourceDirectory) }
                        var current = stat(), openedSource = stat()
                        guard lstat(root.path, &current) == 0,
                              current.st_dev == opened.st_dev, current.st_ino == opened.st_ino,
                              fstat(sourceDirectory, &openedSource) == 0,
                              openedSource.st_dev == parentInfo.st_dev, openedSource.st_ino == parentInfo.st_ino,
                              try volume(parent, matching: journal.sourceVolume) == journal.sourceVolume else {
                            throw Failure.changedSource
                        }
                        renamed = renameat(sourceDirectory, source.lastPathComponent, fd, retained.lastPathComponent)
                    } else {
                        renamed = renameat(AT_FDCWD, source.path, fd, retained.lastPathComponent)
                    }
                    guard renamed == 0 else { throw ioFailure(.changedSource) }
                    try synchronize(fd)
                } else {
                    guard renamex_np(source.path, retained.path, UInt32(RENAME_EXCL)) == 0 else { throw ioFailure(.changedSource) }
                }
                for folder in [root, parent] {
                    let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard fd >= 0 else { throw ioFailure(.changedSource) }
                    defer { close(fd) }
                    try synchronize(fd)
                }
            } else {
                guard rename(source.path, retained.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
            try fault(.retainedSource)
            guard try proof(retained) == expected else { throw Failure.changedSource }
            if journal.retainsLoopbackNFSSource { try verifyRetainedNFSSource(journal) }
            for entry in journal.entries {
                if let attributes = entry.metadata {
                    let item = entry.path.isEmpty ? retained : retained.appendingPathComponent(entry.path, isDirectory: entry.directory)
                    // Retention already committed. Finish its proof/receipt so
                    // a late Cancel cannot hide the source recovery location.
                    guard try verifyMetadata(attributes, at: item) else { throw Failure.changedSource }
                }
            }
            let fd = open(originalSource.deletingLastPathComponent().path, O_RDONLY | O_NOFOLLOW)
            guard fd >= 0 else { throw Failure.changedSource }
            defer { close(fd) }
            try synchronize(fd)
        }
        journal.state = .completed; try log.persist(journal)
        return .completed
    }
}
#endif
