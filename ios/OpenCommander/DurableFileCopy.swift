import Foundation
import Darwin
import CryptoKit
#if os(macOS) || targetEnvironment(macCatalyst)

/// A private, journaled regular-file copy. Incomplete output is never visible
/// at the destination. Recovery requires an explicit resume by the caller.
enum DurableFileCopy {
    enum Failure: Int, CustomNSError, LocalizedError {
        // Stable stored identity; never depend on the app module's Swift error
        // domain or persist an OS-generated, language-frozen description.
        case unsafePath = 0, changedSource = 1, changedPartial = 2, invalidJournal = 3, interrupted = 4, uncertainPublication = 5
        case targetVolumeChanged = 6, targetLockUnavailable = 7, sourceVolumeChanged = 8
        case exclusivePublicationUnavailable = 9
        static var errorDomain: String { "OpenCommander.DurableFileCopy" }
        var errorCode: Int { rawValue }
        var errorDescription: String? {
            switch self {
            case .interrupted: return L10n.get("history_error_cancelled")
            case .targetVolumeChanged: return L10n.get("transfer_target_volume_changed")
            case .sourceVolumeChanged: return L10n.get("transfer_source_volume_changed")
            case .targetLockUnavailable: return L10n.get("transfer_metadata_unsupported")
            case .exclusivePublicationUnavailable: return L10n.get("transfer_ntfs_legacy_restart")
            default: return L10n.get("transfer_integrity_changed")
            }
        }
        var errorUserInfo: [String: Any] { [NSLocalizedDescriptionKey: errorDescription!] }
    }
    enum Control { case proceed, pause, cancel }
    enum WorkPhase: String, Codable { case planning, checkingPartial, verifying, copying, publishing, moving }
    struct Activity {
        var phase: WorkPhase
        var done: Int64 = 0
        var total: Int64 = 0
        var countsEntries = false
        var checksReceipt = false
        var directoryCheck: TransferDirectoryCheck?
    }
    enum State: String, Codable { case copying, paused, cancelled, publishing, completed }
    struct Identity: Codable, Equatable {
        var device: UInt64
        var inode: UInt64
        var size: Int64
        var seconds: Int64
        var nanoseconds: Int64

        func matchesExceptForRoundedTimestamp(_ other: Identity) -> Bool {
            device == other.device && inode == other.inode && size == other.size &&
                seconds == other.seconds && (0..<1_000_000_000).contains(nanoseconds) &&
                (0..<1_000_000_000).contains(other.nanoseconds) && abs(nanoseconds - other.nanoseconds) <= 1_000
        }
    }

    static func verifySourceVolume(_ expected: String, at source: URL) throws {
        var probe = source
        while true {
            do {
                guard try VolumeIdentity.matches(expected, at: probe) else { throw Failure.sourceVolumeChanged }
                // Finding the volume above a missing path explains the failure.
                // The missing path itself must never be accepted for this attempt.
                guard probe == source else { throw Failure.changedSource }
                return
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                let parent = probe.deletingLastPathComponent()
                guard parent.path != probe.path else { throw error }
                probe = parent
            }
        }
    }
    struct Journal: Codable {
        var version = 1
        var id: UUID
        var source: String
        var destination: String
        var sourceIdentity: Identity
        var targetDevice: UInt64
        var offset: Int64 = 0
        var state: State = .copying
        var publishedIdentity: Identity?
        var publicationProof: Data?
        var linkedPublication: Bool?
        var sourceContentProof: Data?
        var sourceVolume: String?
        var targetVolume: String?
        var stageInode: UInt64?
        var payloadInode: UInt64?
    }
    struct Result {
        let staging: URL; let destination: URL; let state: State; let bytes: Int64
        var payloadDiscarded = false
    }

    static func lockStage(_ descriptor: Int32) throws {
        guard flock(descriptor, LOCK_EX | LOCK_NB) != 0 else { return }
        let code = errno
        switch code {
        case EWOULDBLOCK, EAGAIN: throw Failure.interrupted
        case ENOLCK, ENOTSUP, EOPNOTSUPP: throw Failure.targetLockUnavailable
        default: throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    static func publishExclusively(_ source: URL, _ destination: URL) throws {
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) != 0 else { return }
        let code = POSIXErrorCode(rawValue: errno) ?? .EIO
        if code == .ENOTSUP || code == .EOPNOTSUPP {
            var volume = statfs()
            if statfs(destination.deletingLastPathComponent().path, &volume) == 0,
               CommanderFileProperties.isFSKitNTFS(volume) {
                throw Failure.exclusivePublicationUnavailable
            }
        }
        throw POSIXError(code)
    }

    private static func finishLinkedPublication(_ payload: URL, destination: URL, expected: Identity) throws {
        // Keep the private name until the no-replace link is durable.
        try syncDirectory(destination.deletingLastPathComponent())
        var target = stat()
        guard lstat(destination.path, &target) == 0,
              target.st_mode & S_IFMT == S_IFREG, identity(target) == expected else {
            throw Failure.uncertainPublication
        }
        var info = stat()
        guard lstat(payload.path, &info) == 0 else {
            if errno == ENOENT { return }
            throw Failure.uncertainPublication
        }
        guard info.st_mode & S_IFMT == S_IFREG, identity(info) == expected else {
            throw Failure.uncertainPublication
        }
        guard unlink(payload.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private static func identity(_ fd: Int32) throws -> Identity {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw Failure.unsafePath }
        return identity(info)
    }

    private static func identity(_ info: stat) -> Identity {
        return Identity(device: UInt64(info.st_dev), inode: UInt64(info.st_ino), size: info.st_size,
            seconds: Int64(info.st_mtimespec.tv_sec), nanoseconds: Int64(info.st_mtimespec.tv_nsec))
    }

    private static func contentProof(_ fd: Int32, size: Int64, check: () throws -> Void) throws -> Data {
        var digest = SHA256()
        var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
        var offset: Int64 = 0
        while offset < size {
            try check()
            let wanted = Int(min(Int64(buffer.count), size - offset))
            let count = pread(fd, &buffer, wanted, off_t(offset))
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw Failure.changedSource }
            buffer.withUnsafeBytes { digest.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0.prefix(count))) }
            offset += Int64(count)
        }
        try check()
        return Data(digest.finalize())
    }

    private static func sourceStillNamed(_ url: URL, _ expected: Identity) -> Bool {
        var named = stat()
        return lstat(url.path, &named) == 0 && named.st_mode & S_IFMT == S_IFREG && identity(named) == expected
    }
    private static func openSource(_ path: String, otherwise failure: Failure) throws -> Int32 {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd < 0 else { return fd }
        switch errno {
        case EACCES: throw POSIXError(.EACCES)
        case EPERM: throw POSIXError(.EPERM)
        default: throw failure
        }
    }
    private static func directoryDevice(_ url: URL, reportMissing: Bool = false) throws -> UInt64 {
        // Reject aliases in every component, rather than following a swapped
        // staging symlink during restart. Explicit resolved paths can be used.
        var path = URL.nativeFileURL("/", isDirectory: true)
        for component in url.pathComponents.dropFirst() {
            guard component != ".", component != ".." else { throw Failure.unsafePath }
            path = path.appendingNativePath(component, isDirectory: true)
            var info = stat()
            guard lstat(path.path, &info) == 0 else {
                if reportMissing, errno == ENOENT { throw POSIXError(.ENOENT) }
                throw Failure.unsafePath
            }
            guard info.st_mode & S_IFMT == S_IFDIR else { throw Failure.unsafePath }
        }
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw Failure.unsafePath }
        return UInt64(info.st_dev)
    }
    private static func syncDirectory(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.unsafePath }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    private static func save(_ journal: Journal, in staging: URL) throws {
        let pending = staging.appendingNativePath("journal-next-\(UUID().uuidString).json")
        let final = staging.appendingNativePath("journal.json")
        let fd = open(pending.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Failure.unsafePath }
        defer { close(fd) }
        let data = try JSONEncoder().encode(journal)
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                guard count > 0 else { throw POSIXError(POSIXErrorCode(rawValue: count < 0 ? errno : EIO) ?? .EIO) }
                offset += count
            }
        }
        guard fsync(fd) == 0, rename(pending.path, final.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try syncDirectory(staging)
    }
    static func create(source: URL, destination: URL, sourceHome: URL? = nil,
                       selectedSource: SelectedFileIdentity? = nil, check: () throws -> Void = {}) throws -> URL {
        let parent = destination.deletingLastPathComponent()
        let device = try directoryDevice(parent)
        try SafeFileOperations.prepareICloudSource(source, home: sourceHome, check: check)
        let fd = try openSource(source.path, otherwise: .unsafePath)
        defer { close(fd) }
        // Opening a FIFO must never wait for a writer before fstat rejects it.
        let sourceIdentity = try identity(fd)
        if let selectedSource {
            var opened = stat()
            guard fstat(fd, &opened) == 0, selectedSource.matches(opened, at: source) else {
                throw SelectedFileIdentity.Mismatch()
            }
        }
        guard source.standardizedFileURL != destination.standardizedFileURL else { throw Failure.unsafePath }
        var sourceContentProof: Data?
        if SafeFileOperations.providerLocation(source, home: sourceHome) {
            sourceContentProof = try contentProof(fd, size: sourceIdentity.size, check: check)
            guard try identity(fd) == sourceIdentity, sourceStillNamed(source, sourceIdentity) else {
                throw Failure.changedSource
            }
        }
        try selectedSource?.verify(at: source)
        let id = UUID()
        let staging = parent.appendingNativePath(".OpenCommanderTransfer-\(id.uuidString)", isDirectory: true)
        guard mkdir(staging.path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do {
            var info = stat()
            guard lstat(staging.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw Failure.unsafePath }
            try save(Journal(id: id, source: source.path,
                destination: destination.path, sourceIdentity: sourceIdentity,
                targetDevice: device, sourceContentProof: sourceContentProof, sourceVolume: try VolumeIdentity.token(at: source),
                targetVolume: try VolumeIdentity.token(at: parent), stageInode: UInt64(info.st_ino)), in: staging)
            try syncDirectory(parent)
            return staging
        } catch {
            // Retain the private staging folder on durable-write failure; never
            // delete an uncertain recovery artifact automatically.
            throw error
        }
    }
    static func inspect(_ staging: URL) throws -> Journal {
        _ = try directoryDevice(staging, reportMissing: true)
        let journalURL = staging.appendingNativePath("journal.json")
        let fd = open(journalURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.invalidJournal }
        defer { close(fd) }
        let info = try identity(fd)
        guard info.size > 0, info.size <= 64 * 1024 else { throw Failure.invalidJournal }
        var data = Data(count: Int(info.size))
        let count = data.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        guard count == data.count, let journal = try? JSONDecoder().decode(Journal.self, from: data),
            journal.version == 1, journal.offset >= 0, journal.offset <= journal.sourceIdentity.size,
            !journal.source.contains("\0"), !journal.destination.contains("\0"),
            journal.sourceContentProof.map({ $0.count == SHA256.Digest.byteCount }) ?? true,
            URL.nativeFileURL(journal.destination).deletingLastPathComponent().path.utf8
                .elementsEqual(staging.deletingLastPathComponent().path.utf8),
            staging.lastPathComponent == ".OpenCommanderTransfer-\(journal.id.uuidString)" else { throw Failure.invalidJournal }
        return journal
    }
    private static func discardPayload(_ staging: URL, journal: Journal) throws -> Bool {
        // Old journals cannot prove which private file they created. Keep
        // their partial data rather than adopting the current path occupant.
        guard let stageInode = journal.stageInode else { return false }
        let directory = open(staging.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(directory) }
        var stage = stat(), payload = stat()
        guard fstat(directory, &stage) == 0, stage.st_uid == geteuid(), stage.st_mode & 0o022 == 0,
              UInt64(stage.st_dev) == journal.targetDevice, UInt64(stage.st_ino) == stageInode else { throw Failure.unsafePath }
        if fstatat(directory, "payload", &payload, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } else {
            guard let inode = journal.payloadInode else { return false }
            guard payload.st_mode & S_IFMT == S_IFREG, payload.st_nlink == 1, payload.st_uid == geteuid(),
                  payload.st_dev == stage.st_dev, UInt64(payload.st_ino) == inode else { throw Failure.changedPartial }
            guard unlinkat(directory, "payload", 0) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        // A retry after unlink/fsync or queue-store interruption can safely
        // acknowledge the missing payload using the retained cancelled journal.
        guard fsync(directory) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return true
    }

    /// The cancelled journal is kept so a retry can acknowledge the missing
    /// payload. An unexpected entry may still contain data and must not count
    /// as part of that journal.
    static func hasOnlyCancelledCheckpointFiles(_ staging: URL, inode: UInt64) throws -> Bool {
        let descriptor = open(staging.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw Failure.unsafePath }
        defer { close(descriptor) }
        var opened = stat(), current = stat()
        guard fstat(descriptor, &opened) == 0, UInt64(opened.st_ino) == inode,
              opened.st_uid == geteuid(), opened.st_mode & 0o022 == 0 else { throw Failure.unsafePath }
        let names = try FileManager.default.contentsOfDirectory(atPath: staging.path)
        guard Set(names) == ["journal.json", "worker.lock"] else { return false }
        for name in names {
            var file = stat()
            guard fstatat(descriptor, name, &file, AT_SYMLINK_NOFOLLOW) == 0,
                  file.st_mode & S_IFMT == S_IFREG, file.st_nlink == 1,
                  file.st_uid == opened.st_uid, file.st_dev == opened.st_dev,
                  name != "worker.lock" || file.st_size == 0 else { return false }
        }
        let saved = try inspect(staging)
        guard lstat(staging.path, &current) == 0, opened.st_ino == current.st_ino,
              opened.st_dev == current.st_dev else { throw Failure.unsafePath }
        return saved.state == .cancelled && saved.stageInode == inode
    }

    #if OPENCOMMANDER_NAS || targetEnvironment(macCatalyst)
    /// Reuse the old copy intent only after the original and the uncommitted
    /// payload prove the same bytes. The new engine still claims the name itself.
    static func prepareLegacyNTFSCopy(_ staging: URL, source: URL, destination: URL,
                                      check: () throws -> Void) throws -> URL? {
        func reachedPublication(_ saved: Journal) -> Bool {
            saved.state == .paused && saved.offset == saved.sourceIdentity.size &&
                saved.payloadInode != nil && saved.publishedIdentity?.inode == saved.payloadInode &&
                saved.publishedIdentity?.size == saved.offset && saved.targetVolume?.hasPrefix("ntfs:") == true
        }
        // A reconnect or a conflict can supersede the queue's last error.
        // Use the durable publication checkpoint instead of that presentation.
        guard reachedPublication(try inspect(staging)) else { return nil }
        func validated(_ info: stat) throws -> Journal {
            let saved = try inspect(staging)
            guard reachedPublication(saved), saved.source.utf8.elementsEqual(source.path.utf8),
                  saved.destination.utf8.elementsEqual(destination.path.utf8),
                  saved.stageInode == UInt64(info.st_ino), info.st_uid == geteuid(),
                  info.st_mode & 0o022 == 0, let token = saved.targetVolume else { throw Failure.invalidJournal }
            guard try VolumeIdentity.matches(token, at: destination.deletingLastPathComponent()) else {
                throw Failure.targetVolumeChanged
            }
            return saved
        }
        let lock = try VolumeIdentity.openVerifiedStageLock(staging, named: "worker.lock") { _ = try validated($0) }
        defer { close(lock) }
        try lockStage(lock)
        defer { _ = flock(lock, LOCK_UN) }
        var stageInfo = stat()
        guard lstat(staging.path, &stageInfo) == 0 else { throw Failure.unsafePath }
        let saved = try validated(stageInfo)
        if let expected = saved.sourceVolume {
            try verifySourceVolume(expected, at: source)
        }
        let sourceFD = try openSource(source.path, otherwise: .changedSource)
        defer { close(sourceFD) }
        let payloadFD = open(staging.appendingNativePath("payload").path,
                             O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard payloadFD >= 0 else { throw Failure.changedPartial }
        defer { close(payloadFD) }
        let original = try identity(sourceFD)
        let payload = try identity(payloadFD)
        var expected = saved.sourceIdentity
        if saved.sourceVolume != nil { expected.device = original.device }
        guard original == expected, sourceStillNamed(source, original) else { throw Failure.changedSource }
        guard payload.device == UInt64(stageInfo.st_dev), payload.inode == saved.payloadInode,
              payload.size == saved.offset else { throw Failure.changedPartial }
        let digest = try contentProof(sourceFD, size: original.size, check: check)
        guard try contentProof(payloadFD, size: payload.size, check: check) == digest,
              saved.sourceContentProof.map({ $0 == digest }) ?? true,
              try identity(payloadFD) == payload else { throw Failure.changedPartial }
        var info = stat()
        guard fstat(sourceFD, &info) == 0, try identity(sourceFD) == original,
              sourceStillNamed(source, original) else { throw Failure.changedSource }
        let selected = SelectedFileIdentity(info).bindingNTFSVolume(at: source)
        return try NASExclusiveCopy.create(source: source, target: destination,
            journalParent: destination.deletingLastPathComponent(), selectedSource: selected,
            verifiedSourceInventory: ["": digest], check: check,
            expectedPlanningVolumes: .init(source: saved.sourceVolume, target: saved.targetVolume))
    }

    #endif

    static func resume(_ staging: URL, blockSize: Int = 1024 * 1024,
                       control: () -> Control = { .proceed },
                       progress: (Int64, Int64) -> Void = { _, _ in },
                       activity: (Activity) -> Void = { _ in },
                       discardCancelledPayload: Bool = false,
                       sourceHome: URL? = nil,
                       publicationProof: ((URL, URL) throws -> Data)? = nil) throws -> Result {
        guard blockSize > 0, blockSize <= 8 * 1024 * 1024 else { throw Failure.invalidJournal }
        func verifiedTarget(_ journal: Journal) throws -> UInt64 {
            let parent = URL.nativeFileURL(journal.destination).deletingLastPathComponent()
            let device = try directoryDevice(parent, reportMissing: true)
            if let expected = journal.targetVolume {
                guard try VolumeIdentity.matches(expected, at: parent) else { throw Failure.targetVolumeChanged }
            } else {
                guard device == journal.targetDevice else { throw Failure.targetVolumeChanged }
            }
            // FSKit NTFS may refuse a writable open as EACCES even
            // when the original volume was recognized. Report write protection.
            if CommanderFileProperties.isReadOnlyFileSystem(at: parent) { throw POSIXError(.EROFS) }
            return device
        }
        let lock = try VolumeIdentity.openVerifiedStageLock(staging, named: "worker.lock") { stage in
            let saved = try inspect(staging)
            guard UInt64(stage.st_dev) == (try verifiedTarget(saved)),
                  saved.stageInode == nil || saved.stageInode == UInt64(stage.st_ino) else { throw Failure.unsafePath }
        }
        defer { close(lock) }
        try lockStage(lock)
        defer { _ = flock(lock, LOCK_UN) }
        var journal = try inspect(staging)
        progress(journal.offset, journal.sourceIdentity.size)
        let destination = URL.nativeFileURL(journal.destination)
        let currentTargetDevice = try verifiedTarget(journal)
        if journal.targetVolume != nil {
            // BSD/VFS device numbers are mount-session identities. A verified
            // volume UUID plus inode/content checks permits explicit remount recovery.
            journal.targetDevice = currentTargetDevice
            if journal.publishedIdentity != nil { journal.publishedIdentity?.device = currentTargetDevice }
        }
        if journal.state == .publishing {
            // Reconcile only a public name with the saved inode and metadata.
            let target = open(destination.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            if target >= 0 {
                defer { close(target) }
                guard let expected = journal.publishedIdentity, try identity(target) == expected else {
                    throw Failure.uncertainPublication
                }
                let payload = staging.appendingNativePath("payload")
                if journal.linkedPublication == true {
                    try finishLinkedPublication(payload, destination: destination, expected: expected)
                } else {
                    guard access(payload.path, F_OK) != 0, errno == ENOENT else { throw Failure.uncertainPublication }
                    try syncDirectory(destination.deletingLastPathComponent())
                }
                journal.state = .completed; try save(journal, in: staging)
            } else {
                guard errno == ENOENT else { throw Failure.uncertainPublication }
                let partial = open(staging.appendingNativePath("payload").path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard partial >= 0 else { throw Failure.uncertainPublication }
                defer { close(partial) }
                guard let expected = journal.publishedIdentity, try identity(partial) == expected else { throw Failure.uncertainPublication }
                journal.state = .paused; try save(journal, in: staging)
            }
        }
        if journal.state == .completed {
            let completed = open(destination.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard completed >= 0 else { throw Failure.uncertainPublication }
            defer { close(completed) }
            guard let expected = journal.publishedIdentity, try identity(completed) == expected else { throw Failure.uncertainPublication }
            return Result(staging: staging, destination: destination, state: .completed, bytes: journal.offset)
        }
        func stop(_ command: Control) throws -> Result {
            let wasCancelled = journal.state == .cancelled
            journal.state = command == .pause ? .paused : .cancelled
            if !wasCancelled { try save(journal, in: staging) }
            let discarded = command == .cancel && discardCancelledPayload
                ? try discardPayload(staging, journal: journal) : false
            return Result(staging: staging, destination: destination, state: journal.state,
                          bytes: discarded ? 0 : journal.offset, payloadDiscarded: discarded)
        }
        if discardCancelledPayload, control() == .cancel { return try stop(.cancel) }
        guard journal.state != .cancelled else { throw Failure.interrupted }
        let sourceURL = URL.nativeFileURL(journal.source)
        if let expected = journal.sourceVolume {
            try verifySourceVolume(expected, at: sourceURL)
        }
        func checkReading() throws {
            guard control() == .proceed else { throw Failure.interrupted }
        }
        do {
            try SafeFileOperations.prepareICloudSource(sourceURL, home: sourceHome, check: checkReading)
        } catch Failure.interrupted {
            let command = control()
            guard command != .proceed else { throw Failure.interrupted }
            return try stop(command)
        }
        let source = try openSource(journal.source, otherwise: .changedSource)
        defer { close(source) }
        let currentSourceIdentity = try identity(source)
        if journal.sourceVolume != nil { journal.sourceIdentity.device = currentSourceIdentity.device }
        let iCloudSource = SafeFileOperations.isICloudDriveLocation(sourceURL, home: sourceHome)
        let savedProof = journal.sourceContentProof
        let providerProof = SafeFileOperations.providerLocation(sourceURL, home: sourceHome) ? savedProof : nil
        var mustVerifyNamedSource = currentSourceIdentity != journal.sourceIdentity
        let completeSavedData = journal.offset == journal.sourceIdentity.size
        if mustVerifyNamedSource {
            guard currentSourceIdentity.matchesExceptForRoundedTimestamp(journal.sourceIdentity) else { throw Failure.changedSource }
            if let providerProof {
                do {
                    guard try contentProof(source, size: currentSourceIdentity.size, check: checkReading) == providerProof else {
                        throw Failure.changedSource
                    }
                } catch Failure.interrupted {
                    let command = control()
                    guard command != .proceed else { throw Failure.interrupted }
                    return try stop(command)
                }
            } else if !iCloudSource || !completeSavedData {
                throw Failure.changedSource
            }
        }
        let payloadURL = staging.appendingNativePath("payload")
        let flags = O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        let existing = open(payloadURL.path, flags)
        let created = existing < 0 && errno == ENOENT && journal.offset == 0 && journal.payloadInode == nil
        let payload = created ? open(payloadURL.path, flags | O_CREAT | O_EXCL, 0o600) : existing
        guard payload >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(payload) }
        let partialIdentity = try identity(payload)
        guard partialIdentity.size >= journal.offset else { throw Failure.changedPartial }
        var payloadInfo = stat()
        guard fstat(payload, &payloadInfo) == 0, payloadInfo.st_nlink == 1,
            payloadInfo.st_uid == geteuid() else { throw Failure.unsafePath }
        if created { journal.payloadInode = UInt64(payloadInfo.st_ino) }
        if let inode = journal.payloadInode, inode != UInt64(payloadInfo.st_ino) { throw Failure.changedPartial }
        var buffer = [UInt8](repeating: 0, count: blockSize)
        func verifyBytes(upTo total: Int64, phase: WorkPhase) throws -> Result? {
            guard total > 0 else { return nil }
            var verified: Int64 = 0
            var partial = [UInt8](repeating: 0, count: blockSize)
            activity(Activity(phase: phase, total: total))
            while verified < total {
                let command = control()
                if command != .proceed { return try stop(command) }
                let wanted = Int(min(Int64(blockSize), total - verified))
                let a = pread(source, &buffer, wanted, off_t(verified))
                let b = pread(payload, &partial, wanted, off_t(verified))
                guard a == wanted, b == wanted, buffer.prefix(wanted).elementsEqual(partial.prefix(wanted)) else {
                    throw Failure.changedPartial
                }
                verified += Int64(wanted)
                activity(Activity(phase: phase, done: verified, total: total))
            }
            return nil
        }
        if let result = try verifyBytes(upTo: journal.offset, phase: .checkingPartial) { return result }
        guard try identity(source) == currentSourceIdentity,
              !mustVerifyNamedSource || sourceStillNamed(sourceURL, currentSourceIdentity) else { throw Failure.changedSource }
        journal.sourceIdentity = currentSourceIdentity
        guard ftruncate(payload, off_t(journal.offset)) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        journal.state = .copying
        activity(Activity(phase: .copying))
        try save(journal, in: staging)
        while journal.offset < journal.sourceIdentity.size {
            let command = control()
            if command != .proceed {
                return try stop(command)
            }
            let wanted = Int(min(Int64(blockSize), journal.sourceIdentity.size - journal.offset))
            let count = pread(source, &buffer, wanted, off_t(journal.offset))
            guard count == wanted else { throw Failure.changedSource }
            var written = 0
            while written < count {
                let step = buffer.withUnsafeBytes {
                    pwrite(payload, $0.baseAddress!.advanced(by: written), count - written, off_t(journal.offset + Int64(written)))
                }
                guard step > 0 else { throw POSIXError(POSIXErrorCode(rawValue: step < 0 ? errno : EIO) ?? .EIO) }
                written += step
            }
            guard fsync(payload) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            journal.offset += Int64(count)
            try save(journal, in: staging)
            progress(journal.offset, journal.sourceIdentity.size)
        }
        let finalIdentity = try identity(source)
        if finalIdentity != journal.sourceIdentity {
            // A provider can round a timestamp while materializing a file.
            // Check the same inode and compare the whole payload again. New
            // provider journals also bind publication to the original digest.
            guard iCloudSource || providerProof != nil,
                  finalIdentity.matchesExceptForRoundedTimestamp(journal.sourceIdentity) else {
                throw Failure.changedSource
            }
            if let result = try verifyBytes(upTo: journal.offset, phase: .verifying) { return result }
            guard try identity(source) == finalIdentity, sourceStillNamed(sourceURL, finalIdentity) else { throw Failure.changedSource }
            journal.sourceIdentity = finalIdentity
            mustVerifyNamedSource = true
        }
        let finalCommand = control()
        guard finalCommand == .proceed else {
            return try stop(finalCommand)
        }
        if let savedProof {
            do {
                guard try contentProof(payload, size: journal.sourceIdentity.size, check: checkReading) == savedProof else {
                    throw Failure.changedSource
                }
            } catch Failure.interrupted {
                let command = control()
                guard command != .proceed else { throw Failure.interrupted }
                return try stop(command)
            }
        }
#if OPENCOMMANDER_NAS || targetEnvironment(macCatalyst)
        let restoredPortableMetadata = try NASExclusiveCopy.restorePortableExFATMetadata(from: source, to: payload)
#else
        let restoredPortableMetadata = false
#endif
        guard restoredPortableMetadata || fcopyfile(source, payload, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        // The NTFS module masks write bits for the mount, not for the file.
        if CommanderFileProperties.hasSyntheticReadOnlyPermissions(at: sourceURL), fchmod(payload, 0o644) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard fsync(payload) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        activity(Activity(phase: .publishing))
        journal.publishedIdentity = try identity(payload)
        journal.publicationProof = try publicationProof?(payloadURL, destination)
        if mustVerifyNamedSource || savedProof != nil {
            guard try identity(source) == journal.sourceIdentity,
                  sourceStillNamed(sourceURL, journal.sourceIdentity) else { throw Failure.changedSource }
        }
        // The ext4 FSKit driver supports hard links but rejects RENAME_EXCL.
        // Both publication methods atomically refuse existing destinations.
        let linkPublication = CommanderFileProperties.isLocalExt4(at: destination.deletingLastPathComponent())
        journal.linkedPublication = linkPublication ? true : nil
        journal.state = .publishing
        try save(journal, in: staging)
        do {
            if linkPublication {
                guard Darwin.link(payloadURL.path, destination.path) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            } else {
                try publishExclusively(payloadURL, destination)
            }
        } catch {
            journal.state = .paused; try save(journal, in: staging)
            throw error
        }
        if linkPublication, let expected = journal.publishedIdentity {
            try finishLinkedPublication(payloadURL, destination: destination, expected: expected)
        } else {
            try syncDirectory(destination.deletingLastPathComponent())
        }
        journal.state = .completed
        try save(journal, in: staging)
        return Result(staging: staging, destination: destination, state: .completed, bytes: journal.offset)
    }
}
#endif
