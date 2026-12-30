import Foundation
import Darwin
#if os(macOS) || targetEnvironment(macCatalyst)

/// A journaled root transaction. Per-file checkpoints remain private until the
/// entire tree is verified. Existing targets and moved sources are retained.
enum DurableTreeTransfer {
    enum Phase: String, Codable { case copying, paused, cancelled, displacing, publishing, published, moving, reverting, completed }
    struct Entry: Codable {
        var path: String
        var kind: String
        var size: Int64
        var stage: String?
        var output: Data?
        var directoryInode: UInt64?
        var outputInode: UInt64?
    }
    struct Journal: Codable {
        var version = 1
        var id: UUID
        var source: String
        var destination: String
        var sourceFingerprint: Data
        var previousFingerprint: Data?
        var publishedFingerprint: Data?
        var sourceVolume: String?
        var targetVolume: String?
        var targetDevice: UInt64
        var move: Bool
        var replace: Bool
        var phase: Phase = .copying
        var entries: [Entry]
        var stageInode: UInt64?
        var privateStageParent: String?
        var retainedPublishedCopy: Bool?
        var preservesEntryPathBytes: Bool?
        var iCloudFileModificationTimes: [String: Double]?
        var ignoresICloudSourceDirectoryTimes: Bool?
        var legacyNTFSRestorePlan: Data?
    }
    struct Result {
        var state: DurableFileCopy.State
        var bytes: Int64
        var total: Int64
        var backup: URL?
        var quarantine: URL?
        var payloadDiscarded = false
        var retainedPublishedCopy = false
        var retainedPrevious: URL?
    }
    private static let logicalRoot = "OpenCommander-transfer-root"
    private static func entryURL(_ path: String, under root: URL, preserveBytes: Bool?) -> URL {
        guard !path.isEmpty else { return root }
        // Existing jobs may already have decomposed names in their staging tree.
        return preserveBytes == true ? root.appendingNativePath(path) : root.appendingPathComponent(path)
    }
    private static func createPrivateDirectory(_ url: URL) throws {
        guard mkdir(url.path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    private static func digest(_ url: URL, iCloudFileModificationTimes: [String: Double]? = nil,
                               ignoresICloudDirectoryTimes: Bool = false,
                               check: () throws -> Void = {}, progress: ((Int64) -> Void)? = nil,
                               verifiedEntry: ((String, Data) throws -> Void)? = nil) throws -> Data {
        try SafeFileOperations.prepareICloudSource(url, recursively: true, check: check)
        let sourceTimestamp: ((String, Double?) throws -> Double?)? = iCloudFileModificationTimes.map { saved in
            return { path, actual in
                // Rehydration can round regular-file times by fractions of a
                // microsecond. Substitute only the saved time within that
                // tolerance. The snapshot still compares identity and bytes.
                guard let expected = saved[path], let actual,
                      abs(expected - actual) <= 0.000_001 else { throw DurableFileCopy.Failure.changedSource }
                return expected
            }
        }
        return try SafeFileOperations.snapshot(url, rootName: logicalRoot, progress: progress, verifiedEntry: verifiedEntry,
            regularModificationTime: sourceTimestamp, ignoresICloudDirectoryTimes: ignoresICloudDirectoryTimes,
            checkCancellation: check)
    }
    private static func sync(_ directory: URL) throws {
        let fd = open(directory.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw DurableFileCopy.Failure.unsafePath }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw POSIXError(.EIO) }
    }
    private static func directory(_ url: URL, reportMissing: Bool = false) throws -> stat {
        var current = URL.nativeFileURL("/", isDirectory: true), info = stat()
        for component in url.pathComponents.dropFirst() {
            guard component != ".", component != ".." else { throw DurableFileCopy.Failure.unsafePath }
            current = current.appendingNativePath(component, isDirectory: true)
            guard lstat(current.path, &info) == 0 else {
                if reportMissing, errno == ENOENT { throw POSIXError(.ENOENT) }
                throw DurableFileCopy.Failure.unsafePath
            }
            guard info.st_mode & S_IFMT == S_IFDIR else { throw DurableFileCopy.Failure.unsafePath }
        }
        return info
    }
    static func supportsPrivateStage(at localParent: URL, targetParent: URL) -> Bool {
        guard SafeFileOperations.providerLocation(targetParent),
              !SafeFileOperations.providerLocation(localParent),
              let local = try? directory(localParent), let target = try? directory(targetParent) else { return false }
        return local.st_uid == geteuid() && local.st_mode & 0o077 == 0 && local.st_dev == target.st_dev
    }
    // Version 2 checkpoints only the changed entry. Re-encoding every file and
    // the complete source proof after each small file made large trees quadratic.
    // Each entry still gets its own atomic, fsynced checkpoint before work proceeds.
    private struct EntryCheckpoint: Codable {
        var id: UUID
        var index: Int
        var entry: Entry
    }
    private static func writeCheckpoint(_ data: Data, to destination: URL) throws {
        let parent = destination.deletingLastPathComponent()
        let pending = parent.appendingNativePath(".checkpoint-next-\(UUID().uuidString)")
        let fd = open(pending.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd); _ = unlink(pending.path) }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw POSIXError(.EIO) }; offset += count
            }
        }
        guard fsync(fd) == 0, rename(pending.path, destination.path) == 0 else { throw POSIXError(.EIO) }
        try sync(parent)
    }
    private static func checkpointPermissions(_ info: stat, at url: URL) -> Bool {
        guard info.st_uid == geteuid() else { return false }
        if info.st_mode & 0o077 == 0 { return true }
        // FSKit NTFS synthesizes 0644/0755 and leaves chmod unconsumed.
        // Match the established NAS recovery policy: only the owning user may
        // write, and the exception is limited to the actual NTFS filesystem.
        guard info.st_mode & 0o022 == 0 else { return false }
        var filesystem = statfs()
        guard statfs(url.path, &filesystem) == 0 else { return false }
        let type = withUnsafePointer(to: &filesystem.f_fstypename) {
            $0.withMemoryRebound(to: CChar.self, capacity: 16) { String(cString: $0) }
        }
        return ["ntfs", "openntfs", "openntfs2"].contains(type)
    }
    private static func checkpointData(_ file: URL) throws -> Data {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw DurableFileCopy.Failure.invalidJournal }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_nlink == 1, checkpointPermissions(info, at: file), info.st_size > 0, info.st_size <= 64 * 1024 * 1024 else { throw DurableFileCopy.Failure.invalidJournal }
        var data = Data(count: Int(info.st_size))
        try data.withUnsafeMutableBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = read(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw DurableFileCopy.Failure.invalidJournal }; offset += count
            }
        }
        return data
    }
    private static func save(_ journal: Journal, at staging: URL) throws {
        try autoreleasepool {
            try writeCheckpoint(JSONEncoder().encode(journal), to: staging.appendingNativePath("root.json"))
        }
    }
    private static func saveEntry(_ journal: Journal, index: Int, at staging: URL) throws {
        // Existing version-1 work remains readable and writable without migration.
        guard journal.version == 2 else { try save(journal, at: staging); return }
        try autoreleasepool {
            let value = EntryCheckpoint(id: journal.id, index: index, entry: journal.entries[index])
            try writeCheckpoint(JSONEncoder().encode(value), to: staging.appendingNativePath("entries/\(index).json"))
        }
    }
    /// Read-only ownership proof for a caller binding an outer transaction to
    /// this engine. Never recover a stage merely from its filename.
    private static func readBaseJournal(_ staging: URL) throws -> Journal {
        _ = try directory(staging, reportMissing: true)
        let value = try JSONDecoder().decode(Journal.self, from: checkpointData(staging.appendingNativePath("root.json")))
        guard !value.source.contains("\0"), !value.destination.contains("\0") else {
            throw DurableFileCopy.Failure.invalidJournal
        }
        let parent = URL.nativeFileURL(value.destination).deletingLastPathComponent()
        if let path = value.privateStageParent {
            guard path.utf8.elementsEqual(staging.deletingLastPathComponent().path.utf8),
                  value.entries.count == 1, value.entries.first?.kind == FileAttributeType.typeRegular.rawValue,
                  supportsPrivateStage(at: staging.deletingLastPathComponent(), targetParent: parent) else {
                throw DurableFileCopy.Failure.unsafePath
            }
        } else if !parent.path.utf8.elementsEqual(staging.deletingLastPathComponent().path.utf8) {
            throw DurableFileCopy.Failure.invalidJournal
        }
        guard [1, 2].contains(value.version), staging.lastPathComponent == ".OpenCommanderJob-" + value.id.uuidString,
              !value.entries.isEmpty, value.entries.count <= 100_000 else { throw DurableFileCopy.Failure.invalidJournal }
        return value
    }
    static func inspect(_ staging: URL) throws -> Journal {
        var value = try readBaseJournal(staging)
        if value.version == 2 {
            let entries = staging.appendingNativePath("entries", isDirectory: true)
            let info = try directory(entries)
            guard checkpointPermissions(info, at: entries) else { throw DurableFileCopy.Failure.invalidJournal }
            let names = try FileManager.default.contentsOfDirectory(atPath: entries.path)
            guard names.count <= 200_000 else { throw DurableFileCopy.Failure.invalidJournal }
            for name in names {
                // An interrupted atomic write never supersedes the last checkpoint.
                if name.hasPrefix(".checkpoint-next-"), UUID(uuidString: String(name.dropFirst(17))) != nil { continue }
                guard name.hasSuffix(".json"), let index = Int(name.dropLast(5)),
                      index >= 0, index < value.entries.count, name == "\(index).json" else { throw DurableFileCopy.Failure.invalidJournal }
                try autoreleasepool {
                    let saved = try JSONDecoder().decode(EntryCheckpoint.self, from: checkpointData(entries.appendingNativePath(name)))
                    let entry = value.entries[index]
                    guard saved.id == value.id, saved.index == index, saved.entry.path == entry.path,
                          saved.entry.kind == entry.kind, saved.entry.size == entry.size else { throw DurableFileCopy.Failure.invalidJournal }
                    value.entries[index] = saved.entry
                }
            }
        }
        return value
    }
    static func rootFingerprint(_ url: URL, checkCancellation: () throws -> Void = {}) throws -> Data {
        try digest(url, check: checkCancellation)
    }
    /// Capture Undo only if the record and the engine's immutable publication
    /// proof describe the same destination/previous version. This closes the
    /// gap between publishing and constructing a fresh in-memory Undo record.
    static func verifiedCopyUndo(_ staging: URL, displaySource: String) throws -> FileUndoRecord {
        guard try !inspect(staging).move else { throw DurableFileCopy.Failure.uncertainPublication }
        return try verifiedUndo(staging, displaySource: displaySource)
    }
    static func verifiedUndo(_ staging: URL, displaySource: String? = nil) throws -> FileUndoRecord {
        let journal = try inspect(staging)
        guard journal.phase == .completed, let expected = journal.publishedFingerprint else { throw DurableFileCopy.Failure.uncertainPublication }
        let target = URL.nativeFileURL(journal.destination), source = URL.nativeFileURL(journal.source)
        let backup = staging.appendingNativePath("previous")
        let sourceRecovery = source.deletingLastPathComponent().appendingNativePath(".OpenCommanderMoved-" + journal.id.uuidString)
        if journal.retainedPublishedCopy == true {
            guard journal.move, !SafeFileOperations.exists(sourceRecovery) else { throw DurableFileCopy.Failure.uncertainPublication }
        }
        let quarantine = journal.move && journal.retainedPublishedCopy != true ? sourceRecovery : nil
        func verify() throws {
            guard try digest(target) == expected else { throw DurableFileCopy.Failure.uncertainPublication }
            if let previous = journal.previousFingerprint { guard try digest(backup) == previous else { throw DurableFileCopy.Failure.changedPartial } }
            if let quarantine { guard try digest(quarantine) == journal.sourceFingerprint else { throw DurableFileCopy.Failure.changedSource } }
        }
        try verify()
        let record = FileUndoRecord(source: source, destination: target,
            replacedBackup: journal.previousFingerprint == nil ? nil : backup, quarantinedSource: quarantine)
        record.displaySource = displaySource
        try verify()
        try record.verifyUnchangedDestination(); try record.verifyRecovery()
        return record
    }
    static func create(source: URL, destination: URL, move: Bool, replace: Bool,
                       privateStageParent: URL? = nil, selectedSource: SelectedFileIdentity? = nil,
                       check: () throws -> Void = {}, freshCopyProof: ((Data) -> Void)? = nil,
                       earlyProgress: ((Int64) -> Void)? = nil, planningProgress: ((Int) -> Void)? = nil) throws -> URL {
        let fm = FileManager.default, parent = destination.deletingLastPathComponent()
        let info = try directory(parent)
        let stageParent = privateStageParent ?? parent
        if let privateStageParent, !supportsPrivateStage(at: privateStageParent, targetParent: parent) {
            throw DurableFileCopy.Failure.unsafePath
        }
        guard source != destination, parent.path != source.path, !parent.path.hasPrefix(source.path + "/") else { throw DurableFileCopy.Failure.unsafePath }
        try selectedSource?.verify(at: source)
        if move && CommanderFileProperties.isReadOnlyFileSystem(at: source.deletingLastPathComponent()) {
            throw POSIXError(.EROFS)
        }
        try SafeFileOperations.prepareICloudSource(source, recursively: true, check: check)
        // File Provider can touch directory times without changing the tree.
        // Only new read-only copies use a proof that omits those timestamps.
        let ignoresICloudDirectoryTimes = !move && SafeFileOperations.isICloudDirectory(source)
        var plannedFiles = 0
        var iCloudFileModificationTimes: [String: Double]?
        let recordTimestamp: ((String, Double?) throws -> Double?)?
        if !move, SafeFileOperations.isICloudDriveLocation(source) {
            iCloudFileModificationTimes = [:]
            recordTimestamp = { path, value in
                guard let value, value.isFinite else { throw DurableFileCopy.Failure.changedSource }
                iCloudFileModificationTimes?[path] = value
                return value
            }
        } else {
            recordTimestamp = nil
        }
        let immediate = freshCopyProof != nil && !move && !replace && privateStageParent == nil &&
            !SafeFileOperations.providerLocation(source) && !SafeFileOperations.providerLocation(parent)
        let id = UUID(), staging = stageParent.appendingNativePath(".OpenCommanderJob-\(id.uuidString)", isDirectory: true)
        // Clone each regular file as it is discovered on the same APFS
        // volume. Nothing is published until the normal verification passes.
        var fs = statfs(), rootInfo = stat()
        let cloneTree = immediate && earlyProgress != nil && lstat(source.path, &rootInfo) == 0 &&
            rootInfo.st_mode & S_IFMT == S_IFDIR && rootInfo.st_dev == info.st_dev &&
            statfs(parent.path, &fs) == 0 && withUnsafeBytes(of: fs.f_fstypename) {
                $0.prefix { $0 != 0 }.elementsEqual("apfs".utf8)
            }
        var privateRoot: stat?
        var committed = false
        var cloned: Int64 = 0
        var clones = [String: Int]()
        let payload = staging.appendingNativePath("payload", isDirectory: true)
        if cloneTree {
            guard !SafeFileOperations.exists(destination) else { throw SafeFileOperations.conflict(destination) }
            try createPrivateDirectory(staging)
            privateRoot = try directory(staging)
        }
        defer {
            if !committed, let original = privateRoot, let current = try? directory(staging),
               original.st_dev == current.st_dev, original.st_ino == current.st_ino {
                try? fm.removeItem(at: staging)
            }
        }
        var entries: [Entry] = []
        func visit(_ item: URL, _ relative: String) throws {
            try check()
            guard entries.count < 100_000 else { throw DurableFileCopy.Failure.unsafePath }
            let attrs = try fm.attributesOfItem(atPath: item.path)
            guard let type = attrs[.type] as? FileAttributeType, [.typeRegular, .typeDirectory, .typeSymbolicLink].contains(type) else { throw DurableFileCopy.Failure.unsafePath }
            entries.append(Entry(path: relative, kind: type.rawValue, size: type == .typeRegular ? (attrs[.size] as? NSNumber)?.int64Value ?? 0 : 0))
            if cloneTree {
                let index = entries.count - 1
                guard clones.updateValue(index, forKey: relative) == nil else { throw DurableFileCopy.Failure.changedSource }
                let target = entryURL(relative, under: payload, preserveBytes: true)
                if type == .typeDirectory {
                    try createPrivateDirectory(target)
                    entries[index].directoryInode = UInt64(try directory(target).st_ino)
                } else if type == .typeRegular {
                    if clonefile(item.path, target.path, UInt32(CLONE_NOFOLLOW)) == 0 {
                        var copied = stat()
                        guard lstat(target.path, &copied) == 0, copied.st_mode & S_IFMT == S_IFREG,
                              copied.st_size == entries[index].size else {
                            throw DurableFileCopy.Failure.changedSource
                        }
                        entries[index].outputInode = UInt64(copied.st_ino)
                        cloned += copied.st_size
                        earlyProgress?(cloned)
                    } else if ![ENOTSUP, EXDEV, EINVAL, EPERM, EACCES].contains(errno) {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                }
            }
            if type == .typeDirectory {
#if os(macOS) || targetEnvironment(macCatalyst)
                // The private clone tree is indexed by exact path, not enumeration
                // order. Start cloning on the first directory entry. Keep the
                // sorted snapshot and verification before publication unchanged.
                if cloneTree {
                    let fd = open(item.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    guard let dir = fdopendir(fd) else {
                        let code = errno
                        close(fd)
                        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
                    }
                    defer { closedir(dir) }
                    while let name = try NativeDirectoryContents.nextName(in: dir) {
                        try visit(item.appendingNativePath(name), relative.isEmpty ? name : relative + "/" + name)
                    }
                    return
                }
#endif
                let children = try NativeDirectoryContents.children(of: item, preservingPathBytes: true, check: check)
                for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    try visit(child, relative.isEmpty ? child.lastPathComponent : relative + "/" + child.lastPathComponent)
                }
            }
        }
        if cloneTree { try visit(source, "") }
        // A new local copy goes straight into private staging. Its final
        // source check still runs before publication. Never persist this
        // shortcut or apply it to recovery, moves, providers or replacement.
        let initial = try SafeFileOperations.snapshot(source, rootName: logicalRoot,
            verifiedFile: planningProgress.map { report in
                {
                    plannedFiles += 1
                    report(plannedFiles)
                }
            }, inventory: { relative, type, bytes in
                guard cloneTree else { return }
                guard let index = clones.removeValue(forKey: relative), entries[index].kind == type.rawValue else {
                    throw DurableFileCopy.Failure.changedSource
                }
                guard entries[index].outputInode != nil else { return }
                let target = entryURL(entries[index].path, under: payload, preserveBytes: true)
                entries[index].output = try digest(target, check: check, verifiedEntry: { _, actual in
                    guard actual == bytes else { throw DurableFileCopy.Failure.changedSource }
                })
            }, regularModificationTime: recordTimestamp, ignoresICloudDirectoryTimes: ignoresICloudDirectoryTimes,
            checkCancellation: check)
        if !cloneTree { try visit(source, "") }
        if privateStageParent != nil,
           entries.count != 1 || entries.first?.kind != FileAttributeType.typeRegular.rawValue {
            throw DurableFileCopy.Failure.unsafePath
        }
        guard clones.isEmpty else { throw DurableFileCopy.Failure.changedSource }
        guard try immediate || digest(source, iCloudFileModificationTimes: iCloudFileModificationTimes,
                         ignoresICloudDirectoryTimes: ignoresICloudDirectoryTimes, check: check) == initial else {
            throw DurableFileCopy.Failure.changedSource
        }
        let previous = SafeFileOperations.exists(destination) ? try digest(destination, check: check) : nil
        guard previous == nil || replace else { throw SafeFileOperations.conflict(destination) }
        try check()
        try selectedSource?.verify(at: source)
        if !cloneTree { try createPrivateDirectory(staging) }
        try createPrivateDirectory(staging.appendingNativePath("archives"))
        try createPrivateDirectory(staging.appendingNativePath("entries"))
        try save(Journal(version: 2, id: id, source: source.path, destination: destination.path, sourceFingerprint: initial,
            previousFingerprint: previous, sourceVolume: try VolumeIdentity.token(at: source.deletingLastPathComponent()),
            targetVolume: try VolumeIdentity.token(at: parent),
            targetDevice: UInt64(info.st_dev), move: move, replace: replace, entries: entries,
            stageInode: UInt64(try directory(staging).st_ino), privateStageParent: privateStageParent?.path,
            preservesEntryPathBytes: true, iCloudFileModificationTimes: iCloudFileModificationTimes,
            ignoresICloudSourceDirectoryTimes: ignoresICloudDirectoryTimes ? true : nil), at: staging)
        try sync(stageParent)
        committed = true
        if immediate { freshCopyProof?(initial) }
        return staging
    }
    private static func leafInode(_ url: URL) throws -> UInt64 {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw DurableFileCopy.Failure.changedPartial }
        return UInt64(info.st_ino)
    }
    private static func discardPrivateLeaves(_ staging: URL, journal: Journal) throws -> Bool {
        guard let stageInode = journal.stageInode else { return false }
        let root = try directory(staging)
        guard UInt64(root.st_ino) == stageInode, UInt64(root.st_dev) == journal.targetDevice,
              checkpointPermissions(root, at: staging) else { throw DurableFileCopy.Failure.unsafePath }
        let payload = staging.appendingNativePath("payload")
        let source = URL.nativeFileURL(journal.source)
        let directories = Dictionary(uniqueKeysWithValues: journal.entries.compactMap { entry in
            entry.directoryInode.map { (entry.path, $0) }
        })
        var discardedAll = true
        var checkpointDirectories: [String: UInt64] = [:]
        func exists(_ url: URL) throws -> Bool {
            var info = stat()
            if lstat(url.path, &info) == 0 { return true }
            if errno == ENOENT { return false }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        for entry in journal.entries.reversed() {
            let target = entryURL(entry.path, under: payload, preserveBytes: journal.preservesEntryPathBytes)
            let parent = target.deletingLastPathComponent()
            let expectedParent = entry.path.isEmpty ? stageInode : directories[(entry.path as NSString).deletingLastPathComponent]
            if let saved = entry.stage, try exists(URL.nativeFileURL(saved)) {
                let child = URL.nativeFileURL(saved)
                let origin = entryURL(entry.path, under: source, preserveBytes: journal.preservesEntryPathBytes)
                guard child.deletingLastPathComponent() == parent, let expectedParent,
                      UInt64(try directory(parent).st_ino) == expectedParent else { throw DurableFileCopy.Failure.changedPartial }
                let proof = try DurableFileCopy.inspect(child)
                guard proof.source == origin.path, proof.destination == target.path else { throw DurableFileCopy.Failure.invalidJournal }
                let stopped = try DurableFileCopy.resume(child, control: { .cancel }, discardCancelledPayload: true)
                if stopped.state == .cancelled, stopped.payloadDiscarded, let inode = proof.stageInode,
                   try DurableFileCopy.hasOnlyCancelledCheckpointFiles(child, inode: inode) {
                    checkpointDirectories[child.path] = inode
                } else if stopped.state != .completed {
                    discardedAll = false
                }
            }
            guard try exists(target) else { continue }
            let isDirectory = entry.kind == FileAttributeType.typeDirectory.rawValue
            guard let inode = isDirectory ? entry.directoryInode : entry.outputInode,
                  let expectedParent else { discardedAll = false; continue }
            guard UInt64(try directory(parent).st_ino) == expectedParent else { throw DurableFileCopy.Failure.changedPartial }
            let fd = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw DurableFileCopy.Failure.changedPartial }
            defer { close(fd) }
            var opened = stat(), item = stat()
            guard fstat(fd, &opened) == 0, UInt64(opened.st_ino) == expectedParent,
                  UInt64(opened.st_dev) == journal.targetDevice,
                  fstatat(fd, target.lastPathComponent, &item, AT_SYMLINK_NOFOLLOW) == 0,
                  UInt64(item.st_ino) == inode, item.st_dev == opened.st_dev else { throw DurableFileCopy.Failure.changedPartial }
            if isDirectory {
                guard item.st_mode & S_IFMT == S_IFDIR else { throw DurableFileCopy.Failure.changedPartial }
            } else {
                guard item.st_nlink == 1, try digest(target) == entry.output,
                      try leafInode(target) == inode else { throw DurableFileCopy.Failure.changedPartial }
            }
            if unlinkat(fd, target.lastPathComponent, isDirectory ? AT_REMOVEDIR : 0) != 0 {
                if isDirectory, errno == ENOTEMPTY {
                    let children = try NativeDirectoryContents.children(of: target).map(\.lastPathComponent)
                    guard UInt64(try directory(target).st_ino) == inode else { throw DurableFileCopy.Failure.changedPartial }
                    let hasOnlyCheckpoints = try children.allSatisfy { name in
                        let child = target.appendingNativePath(name)
                        guard let expected = checkpointDirectories[child.path] else { return false }
                        return UInt64(try directory(child).st_ino) == expected
                    }
                    if hasOnlyCheckpoints { checkpointDirectories[target.path] = inode }
                    else { discardedAll = false }
                    continue
                }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard fsync(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        return discardedAll
    }
#if OPENCOMMANDER_NAS || targetEnvironment(macCatalyst)
    /// The caller holds the old stage lock. Bind the child restore before it
    /// writes, so either Cancel or Resume can recover the same public copy.
    private static func restoreLegacyPrevious(_ staging: URL, journal: inout Journal,
                                                 privateExFATJournalParent: URL? = nil,
                                                 activity: (DurableFileCopy.Activity) -> Void = { _ in },
                                                 check: () throws -> Void = {}) throws -> URL {
        let backup = staging.appendingNativePath("previous")
        let payload = staging.appendingNativePath("payload")
        let destination = URL.nativeFileURL(journal.destination)
        guard let token = journal.targetVolume,
              privateExFATJournalParent != nil || token.hasPrefix("ntfs:"),
              let previous = journal.previousFingerprint else { throw DurableFileCopy.Failure.invalidJournal }
        // Older jobs can lose the exclusive rename primitive after
        // moving the old target away. Keep the original inode in recovery
        // and restore to the public name through the exclusive-copy engine.
        let verifiedBackup = try digest(backup, check: check)
        guard verifiedBackup == previous else { throw DurableFileCopy.Failure.changedPartial }
        if journal.phase != .cancelled {
            guard let expected = journal.publishedFingerprint, SafeFileOperations.exists(payload),
                  try digest(payload, check: check) == expected else { throw DurableFileCopy.Failure.uncertainPublication }
        }
        let journalParent = privateExFATJournalParent ?? staging
        let restoration = journalParent.appendingNativePath(".OpenCommanderExclusive-" + journal.id.uuidString, isDirectory: true)
        if !SafeFileOperations.exists(restoration) {
            guard journal.legacyNTFSRestorePlan == nil, journal.phase != .cancelled else {
                throw DurableFileCopy.Failure.invalidJournal
            }
            let created = try NASExclusiveCopy.create(source: backup, target: destination, journalParent: journalParent,
                privateExFATJournal: privateExFATJournalParent != nil,
                check: check, expectedPlanningVolumes: .init(source: token, target: token), operationID: journal.id)
            guard created == restoration else { throw DurableFileCopy.Failure.invalidJournal }
        }
        let saved = try NASExclusiveCopy.inspect(restoration)
        let plan = try NASExclusiveCopy.planFingerprint(restoration)
        guard saved.source.utf8.elementsEqual(backup.path.utf8),
              saved.target.utf8.elementsEqual(destination.path.utf8),
              saved.previousProof == nil, saved.move != true,
              saved.sourceVolume == token, saved.targetVolume == token,
              saved.privateExFATJournalParent == privateExFATJournalParent?.path,
              try NASExclusiveCopy.entryFingerprint(saved.entries) == NASExclusiveCopy.rootFingerprint(backup, checkCancellation: check) else {
            throw DurableFileCopy.Failure.changedPartial
        }
        if let recorded = journal.legacyNTFSRestorePlan {
            guard recorded == plan else { throw DurableFileCopy.Failure.invalidJournal }
        } else {
            guard saved.state == .ready else { throw DurableFileCopy.Failure.uncertainPublication }
            // Commit the bound restore intent before allowing target writes.
            journal.phase = .reverting
            journal.legacyNTFSRestorePlan = plan
            try save(journal, at: staging)
        }
        try check()
        let result = try NASExclusiveCopy.resume(restoration, control: {
            do { try check(); return .proceed }
            catch { return .pause }
        }, activity: activity)
        try check()
        guard result == .completed else { throw DurableFileCopy.Failure.uncertainPublication }
        try NASExclusiveCopy.verifyCompletedCopy(NASExclusiveCopy.inspect(restoration), stage: restoration,
                                                previousFingerprint: nil, checkCancellation: check)
        guard try digest(backup, check: check) == previous else { throw DurableFileCopy.Failure.changedPartial }
        return restoration
    }

    /// The old tree engine can fail before finishing its first staged file.
    /// Re-plan from the sealed original while keeping the private tree intact.
    static func prepareLegacyRemovableTree(_ staging: URL, source: URL, destination: URL, move: Bool, replace: Bool,
                                           replacementStageID: UUID? = nil, privateExFATJournalParent: URL? = nil,
                                           check: () throws -> Void) throws -> URL? {
        let parent = destination.deletingLastPathComponent()
        let exFAT = privateExFATJournalParent != nil
        if exFAT, (move || !NASExclusiveCopy.isExFAT(parent)) { return nil }
        func isUncommittedTransfer(_ journal: Journal) -> Bool {
            journal.move == move && journal.replace == replace && (replace || journal.previousFingerprint == nil) &&
                journal.privateStageParent == nil &&
                (exFAT ? journal.targetVolume != nil : journal.targetVolume?.hasPrefix("ntfs:") == true) &&
                ([.copying, .paused].contains(journal.phase) ||
                    (!replace && journal.phase == .publishing && journal.previousFingerprint == nil) ||
                    (replace && journal.previousFingerprint != nil &&
                        [.displacing, .publishing, .reverting].contains(journal.phase))) &&
                (journal.entries.first?.kind == FileAttributeType.typeDirectory.rawValue ||
                    (journal.entries.count == 1 && journal.entries.first?.kind == FileAttributeType.typeRegular.rawValue)) &&
                journal.entries.allSatisfy {
                    $0.kind == FileAttributeType.typeDirectory.rawValue || $0.kind == FileAttributeType.typeRegular.rawValue
                }
        }
        guard isUncommittedTransfer(try readBaseJournal(staging)) else { return nil }
        func verify(_ journal: Journal, stage: stat) throws {
            guard isUncommittedTransfer(journal), journal.source.utf8.elementsEqual(source.path.utf8),
                  journal.destination.utf8.elementsEqual(destination.path.utf8),
                  journal.stageInode == UInt64(stage.st_ino), checkpointPermissions(stage, at: staging),
                  let token = journal.targetVolume else { throw DurableFileCopy.Failure.invalidJournal }
            guard try VolumeIdentity.matches(token, at: parent),
                  stage.st_dev == (try directory(parent)).st_dev else { throw DurableFileCopy.Failure.targetVolumeChanged }
        }
        let lock = try VolumeIdentity.openVerifiedStageLock(staging, named: "root.lock") {
            try verify(readBaseJournal(staging), stage: $0)
        }
        defer { close(lock) }
        try DurableFileCopy.lockStage(lock)
        defer { _ = flock(lock, LOCK_UN) }
        var journal = try inspect(staging)
        let stageInfo = try directory(staging)
        try verify(journal, stage: stageInfo)
        let backup = staging.appendingNativePath("previous")
        let hasDisplacedTarget: Bool
        if replace {
            var previous = stat()
            hasDisplacedTarget = lstat(backup.path, &previous) == 0
            if hasDisplacedTarget {
                guard [.displacing, .publishing, .reverting].contains(journal.phase) else { return nil }
            } else {
                guard errno == ENOENT, journal.legacyNTFSRestorePlan == nil else {
                    throw DurableFileCopy.Failure.changedPartial
                }
            }
        } else { hasDisplacedTarget = false }
        var restoration: URL?
        func verifyPreviousDestination() throws {
            if let restoration {
                let saved = try NASExclusiveCopy.inspect(restoration)
                guard try NASExclusiveCopy.planFingerprint(restoration) == journal.legacyNTFSRestorePlan else {
                    throw DurableFileCopy.Failure.invalidJournal
                }
                try NASExclusiveCopy.verifyCompletedCopy(saved, stage: restoration, previousFingerprint: nil,
                                                        checkCancellation: check)
            } else if let expected = journal.previousFingerprint {
                guard replace, SafeFileOperations.exists(destination),
                      try digest(destination, check: check) == expected else { throw NASExclusiveCopy.Failure.changedTarget }
            }
        }
        if !hasDisplacedTarget { try verifyPreviousDestination() }
        if journal.phase == .publishing {
            // A successful rename would have removed the private payload.
            // Handle already-published cases in the original engine.
            let payload = staging.appendingNativePath("payload")
            guard SafeFileOperations.exists(payload) else { return nil }
            let leaf = journal.entries[0]
            let inode = leaf.kind == FileAttributeType.typeDirectory.rawValue ? leaf.directoryInode : leaf.outputInode
            var owned = stat()
            guard lstat(payload.path, &owned) == 0, UInt64(owned.st_ino) == inode,
                  owned.st_dev == stageInfo.st_dev, let expected = journal.publishedFingerprint,
                  try digest(payload, check: check) == expected else { throw DurableFileCopy.Failure.changedPartial }
        }
        if let token = journal.sourceVolume {
            try DurableFileCopy.verifySourceVolume(token, at: source.deletingLastPathComponent())
        }
        let selected = try SelectedFileIdentity(at: source).bindingNTFSVolume(at: source)
        var inventory: [String: Data] = [:]
        let original = try digest(source, iCloudFileModificationTimes: journal.iCloudFileModificationTimes,
                                  ignoresICloudDirectoryTimes: journal.ignoresICloudSourceDirectoryTimes == true,
                                  check: check, verifiedEntry: { path, digest in
            guard inventory.count < journal.entries.count,
                  inventory.updateValue(digest, forKey: path) == nil else { throw DurableFileCopy.Failure.changedSource }
        })
        guard original == journal.sourceFingerprint, inventory.count == journal.entries.count else {
            throw DurableFileCopy.Failure.changedSource
        }
        if hasDisplacedTarget {
            restoration = try restoreLegacyPrevious(staging, journal: &journal,
                privateExFATJournalParent: privateExFATJournalParent, check: check)
        }
        let journalParent = privateExFATJournalParent ?? parent
        if let replacementStageID {
            let candidate = journalParent.appendingNativePath(".OpenCommanderExclusive-" + replacementStageID.uuidString)
            if SafeFileOperations.exists(candidate) {
                let previous = journal.previousFingerprint == nil ? nil :
                    try NASExclusiveCopy.rootFingerprint(destination, checkCancellation: check)
                let planned = try NASExclusiveCopy.inspect(candidate)
                guard !move, planned.sourceVolume == journal.sourceVolume, planned.targetVolume == journal.targetVolume,
                      planned.privateExFATJournalParent == privateExFATJournalParent?.path,
                      try NASExclusiveCopy.matchesInitialCopy(candidate, source: source, target: destination,
                                                            previousFingerprint: previous, checkCancellation: check) else {
                    throw DurableFileCopy.Failure.invalidJournal
                }
                try verifyPreviousDestination()
                return candidate
            }
        }
        let prepared = try NASExclusiveCopy.create(source: source, target: destination, journalParent: journalParent,
            replace: journal.previousFingerprint != nil, move: move, privateExFATJournal: exFAT, selectedSource: selected,
            verifiedSourceInventory: inventory, check: check,
            expectedPlanningVolumes: .init(source: journal.sourceVolume, target: journal.targetVolume),
            operationID: replacementStageID)
        // Keep the original path spellings, identity and metadata authoritative
        // through the end of planning, in addition to the entry digests.
        guard try digest(source, iCloudFileModificationTimes: journal.iCloudFileModificationTimes,
                         ignoresICloudDirectoryTimes: journal.ignoresICloudSourceDirectoryTimes == true,
                         check: check) == original else { throw DurableFileCopy.Failure.changedSource }
        try verifyPreviousDestination()
        return prepared
    }
#endif

    static func resume(_ staging: URL, freshCopyProof: Data? = nil, control: () -> DurableFileCopy.Control = { .proceed },
                       progress: (Int64, Int64) -> Void = { _, _ in },
                       fileProgress: (Int, Int) -> Void = { _, _ in },
                       activity: @escaping (DurableFileCopy.Activity) -> Void = { _ in },
                       discardCancelledPayload: Bool = false,
                       sourceRetained: (() -> Void)? = nil,
                       publish: (URL, URL) throws -> Void = DurableFileCopy.publishExclusively) throws -> Result {
        func verifiedTarget(_ journal: Journal) throws -> UInt64 {
            let parent = URL.nativeFileURL(journal.destination).deletingLastPathComponent()
            let device = UInt64(try directory(parent, reportMissing: true).st_dev)
            if let expected = journal.targetVolume {
                guard try VolumeIdentity.matches(expected, at: parent) else { throw DurableFileCopy.Failure.targetVolumeChanged }
            } else {
                guard device == journal.targetDevice else { throw DurableFileCopy.Failure.targetVolumeChanged }
            }
            // FSKit NTFS may refuse a writable open as EACCES even
            // when the original volume was recognized. Report write protection.
            if CommanderFileProperties.isReadOnlyFileSystem(at: parent) { throw POSIXError(.EROFS) }
            return device
        }
        let fd = try VolumeIdentity.openVerifiedStageLock(staging, named: "root.lock") { stage in
            let saved = try readBaseJournal(staging)
            guard UInt64(stage.st_dev) == (try verifiedTarget(saved)),
                  saved.stageInode == nil || saved.stageInode == UInt64(stage.st_ino) else {
                throw DurableFileCopy.Failure.unsafePath
            }
        }
        defer { close(fd) }
        try DurableFileCopy.lockStage(fd)
        defer { _ = flock(fd, LOCK_UN) }
        var journal = try inspect(staging)
        let fm = FileManager.default, source = URL.nativeFileURL(journal.source), destination = URL.nativeFileURL(journal.destination)
        let payload = staging.appendingNativePath("payload"), backup = staging.appendingNativePath("previous")
        let quarantine = source.deletingLastPathComponent().appendingNativePath(".OpenCommanderMoved-\(journal.id.uuidString)")
        let parent = destination.deletingLastPathComponent()
        if journal.ignoresICloudSourceDirectoryTimes == true,
           (journal.move || journal.iCloudFileModificationTimes == nil) {
            throw DurableFileCopy.Failure.invalidJournal
        }
        guard [1, 2].contains(journal.version), !journal.entries.isEmpty, journal.entries.count <= 100_000,
            journal.entries[0].path.isEmpty,
            staging.lastPathComponent == ".OpenCommanderJob-\(journal.id.uuidString)",
            Set(journal.entries.map(\.path)).count == journal.entries.count else { throw DurableFileCopy.Failure.invalidJournal }
        var total: Int64 = 0
        for entry in journal.entries {
            guard entry.size >= 0, [FileAttributeType.typeDirectory.rawValue, FileAttributeType.typeRegular.rawValue, FileAttributeType.typeSymbolicLink.rawValue].contains(entry.kind) else { throw DurableFileCopy.Failure.invalidJournal }
            if !entry.path.isEmpty {
                guard !entry.path.hasPrefix("/"), !entry.path.contains("\0"),
                      entry.path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
                    throw DurableFileCopy.Failure.invalidJournal
                }
            }
            guard entry.stage?.contains("\0") != true else { throw DurableFileCopy.Failure.invalidJournal }
            let addition = total.addingReportingOverflow(entry.size)
            guard !addition.overflow else { throw DurableFileCopy.Failure.invalidJournal }; total = addition.partialValue
        }
        if let saved = journal.iCloudFileModificationTimes {
            let regularPaths = Set(journal.entries.filter { $0.kind == FileAttributeType.typeRegular.rawValue }.map(\.path))
            guard !journal.move, SafeFileOperations.isICloudDriveLocation(source),
                  Set(saved.keys) == regularPaths, saved.values.allSatisfy(\.isFinite) else {
                throw DurableFileCopy.Failure.invalidJournal
            }
        }
        journal.targetDevice = try verifiedTarget(journal)
        let fileCount = journal.entries.filter { $0.kind != FileAttributeType.typeDirectory.rawValue }.count
        var finishedFiles = journal.entries.filter { $0.kind != FileAttributeType.typeDirectory.rawValue && $0.output != nil }.count
        fileProgress(finishedFiles, fileCount)
        func result(_ state: DurableFileCopy.State, _ bytes: Int64) -> Result {
            let retainedCopy = journal.retainedPublishedCopy == true
            return Result(state: state, bytes: bytes, total: total, backup: journal.previousFingerprint == nil ? nil : backup,
                          quarantine: journal.move && !retainedCopy ? quarantine : nil, retainedPublishedCopy: retainedCopy)
        }
        func cancel() throws -> Result {
            if journal.phase != .cancelled {
                journal.phase = .cancelled
                try save(journal, at: staging)
            }
            var stopped = result(.cancelled, 0)
            if discardCancelledPayload {
                stopped.payloadDiscarded = try discardPrivateLeaves(staging, journal: journal)
            }
            return stopped
        }
        func check() throws { guard control() == .proceed else { throw DurableFileCopy.Failure.interrupted } }
        func verifiedDigest(_ url: URL, bytes: Int64, iCloudFileModificationTimes: [String: Double]? = nil,
                            ignoresICloudDirectoryTimes: Bool = false) throws -> Data {
            activity(.init(phase: .verifying, total: bytes))
            return try digest(url, iCloudFileModificationTimes: iCloudFileModificationTimes,
                              ignoresICloudDirectoryTimes: ignoresICloudDirectoryTimes, check: check, progress: { count in
                activity(.init(phase: .verifying, done: count, total: bytes))
            })
        }
        func revertPublishedDestination() throws {
            guard let published = journal.publishedFingerprint else { throw DurableFileCopy.Failure.invalidJournal }
            journal.phase = .reverting; try save(journal, at: staging)
            if SafeFileOperations.exists(payload) {
                guard try digest(payload) == published else { throw DurableFileCopy.Failure.changedPartial }
            } else {
                guard try digest(destination) == published else { throw DurableFileCopy.Failure.uncertainPublication }
                guard renamex_np(destination.path, payload.path, UInt32(RENAME_EXCL)) == 0 else { throw POSIXError(.EIO) }
                try sync(parent); try sync(staging)
            }
            if let previous = journal.previousFingerprint {
                if SafeFileOperations.exists(backup) {
                    guard !SafeFileOperations.exists(destination), try digest(backup) == previous else { throw DurableFileCopy.Failure.uncertainPublication }
                    guard renamex_np(backup.path, destination.path, UInt32(RENAME_EXCL)) == 0 else { throw POSIXError(.EIO) }
                    try sync(parent); try sync(staging)
                } else { guard try digest(destination) == previous else { throw DurableFileCopy.Failure.uncertainPublication } }
            } else { guard !SafeFileOperations.exists(destination) else { throw DurableFileCopy.Failure.uncertainPublication } }
            journal.publishedFingerprint = nil; journal.phase = .paused; try save(journal, at: staging)
        }
#if OPENCOMMANDER_NAS || targetEnvironment(macCatalyst)
        if discardCancelledPayload, control() == .cancel, journal.replace,
           [.displacing, .publishing, .reverting, .cancelled].contains(journal.phase),
           let token = journal.targetVolume, token.hasPrefix("ntfs:"), NASExclusiveCopy.isFSKitNTFS(parent),
           journal.previousFingerprint != nil, SafeFileOperations.exists(backup) {
            _ = try restoreLegacyPrevious(staging, journal: &journal, activity: activity)
            var stopped = try cancel()
            stopped.retainedPrevious = backup
            return stopped
        }
#endif
        if journal.phase == .reverting { try revertPublishedDestination() }
        if discardCancelledPayload, control() == .cancel {
            if journal.phase == .publishing, !journal.replace, journal.previousFingerprint == nil,
               let expected = journal.publishedFingerprint, let ownedInode = journal.entries[0].directoryInode {
                var fs = statfs(), staged = stat(), visible = stat(), previous = stat()
                // Older FSKit journals could stay in .publishing after the
                // rename was rejected. A distinct visible item is not ours.
                if statfs(parent.path, &fs) == 0, CommanderFileProperties.isFSKitNTFS(fs),
                   lstat(backup.path, &previous) != 0, errno == ENOENT,
                   lstat(payload.path, &staged) == 0, staged.st_mode & S_IFMT == S_IFDIR,
                   UInt64(staged.st_ino) == ownedInode, UInt64(staged.st_dev) == journal.targetDevice,
                   lstat(destination.path, &visible) == 0, visible.st_dev == staged.st_dev,
                   visible.st_ino != staged.st_ino, try digest(payload) == expected {
                    return try cancel()
                }
            }
            if [.displacing, .publishing].contains(journal.phase), SafeFileOperations.exists(payload) {
                try revertPublishedDestination()
            }
            if [.copying, .paused, .cancelled].contains(journal.phase) { return try cancel() }
        }
        if let expected = journal.sourceVolume {
            try DurableFileCopy.verifySourceVolume(expected, at: source.deletingLastPathComponent())
        }
        if [.copying, .paused].contains(journal.phase) {
            let fresh = journal.phase == .copying && freshCopyProof == journal.sourceFingerprint &&
                journal.entries.allSatisfy { $0.stage == nil }
            guard try fresh || verifiedDigest(source, bytes: total, iCloudFileModificationTimes: journal.iCloudFileModificationTimes,
                                     ignoresICloudDirectoryTimes: journal.ignoresICloudSourceDirectoryTimes == true)
                == journal.sourceFingerprint else { throw DurableFileCopy.Failure.changedSource }
            var done = journal.entries.filter { $0.output != nil }.reduce(Int64(0)) { $0 + $1.size }
            let directories = journal.entries.indices.filter { journal.entries[$0].kind == FileAttributeType.typeDirectory.rawValue }
            let leaves = journal.entries.indices.filter { journal.entries[$0].kind != FileAttributeType.typeDirectory.rawValue }
            // Prepare ancestors first, continue the interrupted file next, then
            // start untouched files. Completed outputs are revalidated before
            // publication, without delaying the unfinished file's checkpoint.
            let partials = leaves.filter { journal.entries[$0].output == nil && journal.entries[$0].stage != nil }
            let untouched = leaves.filter { journal.entries[$0].output == nil && journal.entries[$0].stage == nil }
            let completed = leaves.filter { journal.entries[$0].output != nil }
            var pendingOffsets = partials.reduce(into: [Int: Int64]()) { result, index in
                guard let saved = journal.entries[index].stage, let child = try? DurableFileCopy.inspect(URL.nativeFileURL(saved)) else { return }
                result[index] = min(journal.entries[index].size, child.offset)
            }
            func transferredBytes() -> Int64 { done + pendingOffsets.values.reduce(0, +) }
            progress(transferredBytes(), total)
            for index in directories + partials + untouched + completed {
                // Foundation path/listing/JSON temporaries must not live for
                // the entire multi-thousand-entry worker transaction.
                let interrupted: Result? = try autoreleasepool {
                    let entry = journal.entries[index]
                    let origin = entryURL(entry.path, under: source, preserveBytes: journal.preservesEntryPathBytes)
                    let target = entryURL(entry.path, under: payload, preserveBytes: journal.preservesEntryPathBytes)
                    let command = control()
                    if command != .proceed {
                        if command == .cancel, discardCancelledPayload { return try cancel() }
                        journal.phase = command == .pause ? .paused : .cancelled; try save(journal, at: staging)
                        return result(command == .pause ? .paused : .cancelled, transferredBytes())
                    }
                    if entry.kind == FileAttributeType.typeDirectory.rawValue {
                        if let inode = entry.directoryInode { guard UInt64(try directory(target).st_ino) == inode else { throw DurableFileCopy.Failure.changedPartial } }
                        else {
                            if SafeFileOperations.exists(target) {
                                let existing = try directory(target)
                                guard checkpointPermissions(existing, at: target),
                                    try NativeDirectoryContents.children(of: target).isEmpty else { throw DurableFileCopy.Failure.changedPartial }
                            } else { try createPrivateDirectory(target) }
                            journal.entries[index].directoryInode = UInt64(try directory(target).st_ino)
                            try saveEntry(journal, index: index, at: staging)
                        }
                    } else if let fingerprint = entry.output {
                        guard try verifiedDigest(target, bytes: entry.size) == fingerprint else { throw DurableFileCopy.Failure.changedPartial }
                    } else if entry.kind == FileAttributeType.typeSymbolicLink.rawValue {
                        let link = try NativeSymbolicLink(at: origin)
                        let output: NativeSymbolicLink
                        if SafeFileOperations.exists(target) {
                            output = try NativeSymbolicLink(at: target)
                            guard entry.outputInode == output.inode, output.target == link.target else {
                                throw DurableFileCopy.Failure.changedPartial
                            }
                        } else {
                            output = try link.create(at: target)
                        }
                        try sync(target.deletingLastPathComponent())
                        journal.entries[index].outputInode = output.inode
                        journal.entries[index].output = try digest(target, check: check)
                        guard try NativeSymbolicLink(at: target).inode == output.inode else {
                            throw DurableFileCopy.Failure.changedPartial
                        }
                        try saveEntry(journal, index: index, at: staging)
                    } else if entry.kind == FileAttributeType.typeRegular.rawValue {
                        let child: URL
                        if let saved = entry.stage {
                            child = URL.nativeFileURL(saved)
                            guard child.deletingLastPathComponent() == target.deletingLastPathComponent(), child.lastPathComponent.hasPrefix(".OpenCommanderTransfer-") else { throw DurableFileCopy.Failure.invalidJournal }
                            let childJournal = try DurableFileCopy.inspect(child)
                            guard childJournal.source == origin.path, childJournal.destination == target.path else { throw DurableFileCopy.Failure.invalidJournal }
                        }
                        else {
                            let candidates: [URL] = fresh ? [] : try fm.contentsOfDirectory(at: target.deletingLastPathComponent(), includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix(".OpenCommanderTransfer-") }.filter {
                                guard let saved = try? DurableFileCopy.inspect($0) else { return false }
                                return saved.source == origin.path && saved.destination == target.path && saved.offset == 0 && saved.state == .copying
                            }
                            guard candidates.count <= 1 else { throw DurableFileCopy.Failure.changedPartial }
                            child = try candidates.first ?? DurableFileCopy.create(source: origin, destination: target, check: check)
                            journal.entries[index].stage = child.path; try saveEntry(journal, index: index, at: staging)
                        }
                        let copied = try DurableFileCopy.resume(child, control: control, progress: { bytes, _ in
                            progress(done + bytes + pendingOffsets.filter { $0.key != index }.values.reduce(0, +), total)
                        }, activity: activity)
                        if copied.state != .completed {
                            if copied.state == .cancelled, discardCancelledPayload { return try cancel() }
                            journal.phase = copied.state == .paused ? .paused : .cancelled; try save(journal, at: staging)
                            return result(copied.state, done + copied.bytes)
                        }
                        journal.entries[index].output = try verifiedDigest(target, bytes: entry.size)
                        if let inode = try DurableFileCopy.inspect(child).publishedIdentity?.inode {
                            guard try leafInode(target) == inode else { throw DurableFileCopy.Failure.changedPartial }
                            journal.entries[index].outputInode = inode
                        }
                        try saveEntry(journal, index: index, at: staging)
                        done += entry.size
                        pendingOffsets.removeValue(forKey: index)
                    } else { throw DurableFileCopy.Failure.invalidJournal }
                    // Child journals must not be published inside the copied tree.
                    if let saved = journal.entries[index].stage, journal.entries[index].output != nil {
                        let child = URL.nativeFileURL(saved)
                        guard child.deletingLastPathComponent() == target.deletingLastPathComponent(), child.lastPathComponent.hasPrefix(".OpenCommanderTransfer-") else { throw DurableFileCopy.Failure.invalidJournal }
                        if SafeFileOperations.exists(child) {
                            let archives = staging.appendingNativePath("archives")
                            try DurableFileCopy.publishExclusively(child, archives.appendingNativePath(child.lastPathComponent))
                            // Commit both sides of the directory rename before the
                            // next entry checkpoint forgets the old child path.
                            try sync(archives)
                            try sync(child.deletingLastPathComponent())
                        }
                        journal.entries[index].stage = nil; try saveEntry(journal, index: index, at: staging)
                    }
                    if entry.kind != FileAttributeType.typeDirectory.rawValue, entry.output == nil,
                       journal.entries[index].output != nil {
                        finishedFiles += 1
                        fileProgress(finishedFiles, fileCount)
                    }
                    progress(transferredBytes(), total)
                    return nil
                }
                if let interrupted { return interrupted }
            }
            guard try verifiedDigest(source, bytes: total, iCloudFileModificationTimes: journal.iCloudFileModificationTimes,
                                     ignoresICloudDirectoryTimes: journal.ignoresICloudSourceDirectoryTimes == true)
                == journal.sourceFingerprint else { throw DurableFileCopy.Failure.changedSource }
            let sourcePermissionsAreMasked = CommanderFileProperties.hasSyntheticReadOnlyPermissions(at: source)
            for entry in journal.entries.reversed() where entry.kind == FileAttributeType.typeDirectory.rawValue {
                try check()
                let origin = entryURL(entry.path, under: source, preserveBytes: journal.preservesEntryPathBytes)
                let target = entryURL(entry.path, under: payload, preserveBytes: journal.preservesEntryPathBytes)
#if OPENCOMMANDER_NAS || targetEnvironment(macCatalyst)
                let restoredPortableMetadata = try NASExclusiveCopy.restorePortableExFATDirectoryMetadata(from: origin, to: target)
#else
                let restoredPortableMetadata = false
#endif
                guard restoredPortableMetadata ||
                    copyfile(origin.path, target.path, nil, copyfile_flags_t(COPYFILE_METADATA | COPYFILE_NOFOLLOW_SRC | COPYFILE_NOFOLLOW_DST)) == 0 else {
                    throw POSIXError(.EIO)
                }
                // Do not publish the NTFS mount's synthesized write protection
                // as real directory permissions on the destination.
                if sourcePermissionsAreMasked, chmod(target.path, 0o755) != 0 {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                try sync(target)
            }
            journal.publishedFingerprint = try verifiedDigest(payload, bytes: total)
            journal.phase = .displacing; try save(journal, at: staging)
        }
        guard journal.phase != .cancelled else { return result(.cancelled, 0) }
        if journal.phase == .displacing {
            activity(.init(phase: .publishing))
            if let previous = journal.previousFingerprint {
                if SafeFileOperations.exists(backup) { guard try digest(backup) == previous, !SafeFileOperations.exists(destination) else { throw DurableFileCopy.Failure.uncertainPublication } }
                else {
                    guard try digest(destination) == previous else { throw SafeFileOperations.conflict(destination) }
                    try DurableFileCopy.publishExclusively(destination, backup)
                    try sync(parent); try sync(staging)
                }
            } else { guard !SafeFileOperations.exists(destination) else { throw SafeFileOperations.conflict(destination) } }
            journal.phase = .publishing; try save(journal, at: staging)
        }
        if journal.phase == .publishing {
            activity(.init(phase: .publishing))
            guard let expected = journal.publishedFingerprint else { throw DurableFileCopy.Failure.invalidJournal }
            if SafeFileOperations.exists(destination) {
                guard !SafeFileOperations.exists(payload), try digest(destination) == expected else { throw DurableFileCopy.Failure.uncertainPublication }
            } else {
                guard try digest(payload) == expected else { throw DurableFileCopy.Failure.changedPartial }
                do { try publish(payload, destination) }
                catch DurableFileCopy.Failure.exclusivePublicationUnavailable where journal.previousFingerprint == nil {
                    // FSKit rejected the operation before publication. With
                    // no displaced original, cancellation only owns staging.
                    journal.phase = .paused
                    try save(journal, at: staging)
                    throw DurableFileCopy.Failure.exclusivePublicationUnavailable
                }
                catch {
                    if !SafeFileOperations.exists(destination), let previous = journal.previousFingerprint,
                        SafeFileOperations.exists(backup), (try? digest(backup)) == previous {
                        if renamex_np(backup.path, destination.path, UInt32(RENAME_EXCL)) == 0 {
                            journal.phase = .displacing; try? save(journal, at: staging); try? sync(parent)
                        }
                    }
                    throw error
                }
            }
            try sync(parent); journal.phase = .published; try save(journal, at: staging)
        }
        if [.published, .moving].contains(journal.phase) {
            guard let expected = journal.publishedFingerprint else { throw DurableFileCopy.Failure.invalidJournal }
            activity(.init(phase: .verifying, total: total))
            do {
                let observed = try digest(destination, check: {
                    if control() == .pause { throw DurableFileCopy.Failure.interrupted }
                }, progress: { count in
                    activity(.init(phase: .verifying, done: count, total: total))
                })
                guard observed == expected else { throw DurableFileCopy.Failure.uncertainPublication }
            } catch DurableFileCopy.Failure.interrupted {
                return result(.paused, total)
            }
            if journal.move {
                journal.phase = .moving; try save(journal, at: staging)
                activity(.init(phase: .moving))
                if SafeFileOperations.exists(quarantine) {
                    guard !SafeFileOperations.exists(source), try digest(quarantine) == journal.sourceFingerprint else { throw DurableFileCopy.Failure.changedSource }
                } else {
                    func stopBeforeRetiringSource() throws -> Result? {
                        switch control() {
                        case .proceed: return nil
                        case .pause: return result(.paused, total)
                        case .cancel:
                            guard SafeFileOperations.exists(source) else { throw DurableFileCopy.Failure.changedSource }
                            guard try digest(destination) == expected else { throw DurableFileCopy.Failure.uncertainPublication }
                            journal.retainedPublishedCopy = true
                            journal.phase = .completed
                            try save(journal, at: staging)
                            return result(.completed, total)
                        }
                    }
                    if let stopped = try stopBeforeRetiringSource() { return stopped }
                    if CommanderFileProperties.isReadOnlyFileSystem(at: source.deletingLastPathComponent()) {
                        throw POSIXError(.EROFS)
                    }
                    // Publication is already verified and durable. Keep the
                    // destination and any replacement backup while reporting
                    // the unresolved source cleanup.
                    let actualSource = try? digest(source, check: {
                        guard control() == .proceed else { throw DurableFileCopy.Failure.interrupted }
                    })
                    if let stopped = try stopBeforeRetiringSource() { return stopped }
                    guard actualSource == journal.sourceFingerprint else { throw DurableFileCopy.Failure.changedSource }
                    if journal.privateStageParent != nil {
                        // File Provider can reconcile the published name while
                        // we read the source. Recheck before retaining it.
                        let actualTarget = try? digest(destination, check: {
                            guard control() == .proceed else { throw DurableFileCopy.Failure.interrupted }
                        })
                        if let stopped = try stopBeforeRetiringSource() { return stopped }
                        guard actualTarget == expected else { throw DurableFileCopy.Failure.uncertainPublication }
                    }
                    guard renamex_np(source.path, quarantine.path, UInt32(RENAME_EXCL)) == 0 else { throw POSIXError(.EIO) }
                    try sync(source.deletingLastPathComponent())
                    guard try digest(quarantine) == journal.sourceFingerprint else {
                        if !SafeFileOperations.exists(source), renamex_np(quarantine.path, source.path, UInt32(RENAME_EXCL)) == 0 {
                            try sync(source.deletingLastPathComponent())
                        }
                        throw DurableFileCopy.Failure.changedSource
                    }
                    sourceRetained?()
                }
            }
            journal.phase = .completed; try save(journal, at: staging)
        }
        guard journal.phase == .completed, let expected = journal.publishedFingerprint, try digest(destination) == expected else { throw DurableFileCopy.Failure.uncertainPublication }
        return result(.completed, total)
    }
}
#endif
