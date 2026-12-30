#if os(macOS) || targetEnvironment(macCatalyst)
import Foundation
import Darwin

/// A confirmation covers the selected objects only. Never infer permission to
/// delete a hidden recovery tree from confirmation of its enclosing directory.
enum DesktopTrash {
    typealias Identity = DurableTransferQueue.DeletionIdentity
    static func protected(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasPrefix(".opencommander") || lower.hasPrefix("._.opencommander") ||
            [".trash", ".trashes", "$recycle.bin", "system volume information", ".spotlight-v100", ".fseventsd"].contains(lower)
    }

    struct Selection {
        let url: URL
        let identity: Identity
        let parent: Identity
        let bytes: Int64
        private let proof: Data
        private let recovery: Bool

        init(_ url: URL, recovery: Bool = false) throws {
            let directory = url.deletingLastPathComponent().resolvingSymlinksInPath()
            let item = directory.appendingPathComponent(url.lastPathComponent, isDirectory: false)
            guard url.isFileURL, !["", ".", "..", "/"].contains(url.lastPathComponent),
                  !SafeFileOperations.providerLocation(item),
                  recovery || !item.pathComponents.contains(where: DesktopTrash.protected) else { throw POSIXError(.EPERM) }
            self.url = item
            self.recovery = recovery
            parent = try Identity.read(directory)
            identity = try Identity.read(item)
            guard identity.device == parent.device, parent.kind == UInt32(S_IFDIR) else { throw POSIXError(.EXDEV) }
            bytes = try DesktopTrash.measure(item, device: identity.device, protect: true, allocated: false)
            proof = try SafeFileOperations.snapshot(item)
        }

        func remove() throws {
            let directory = url.deletingLastPathComponent()
            let now = try Identity.read(directory)
            guard parent.device == now.device, parent.inode == now.inode,
                  try Identity.read(url) == identity, try SafeFileOperations.snapshot(url) == proof else {
                throw DurableFileCopy.Failure.changedSource
            }
            // No fallback from Trash calls this path. No undo directory is created.
            let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw POSIXError(.EACCES) }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, UInt64(info.st_dev) == parent.device, info.st_ino == parent.inode else {
                throw DurableFileCopy.Failure.changedSource
            }
            try Self.removeEntry(fd, url.lastPathComponent, identity, allowRoot: recovery)
        }

        private static func removeEntry(_ parent: Int32, _ name: String, _ expected: Identity, allowRoot: Bool = false) throws {
            var info = stat()
            guard allowRoot || !DesktopTrash.protected(name),
                  fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  try Identity.read(info) == expected else { throw DurableFileCopy.Failure.changedSource }
            let folder = expected.kind == UInt32(S_IFDIR)
            if folder {
                let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard fd >= 0 else { throw POSIXError(.EACCES) }
                defer { close(fd) }
                guard fstat(fd, &info) == 0, try Identity.read(info) == expected else { throw DurableFileCopy.Failure.changedSource }
                let children = try NativeDirectoryContents.names(in: fd, check: {}).map { child -> (String, Identity) in
                    var childInfo = stat()
                    guard !DesktopTrash.protected(child), fstatat(fd, child, &childInfo, AT_SYMLINK_NOFOLLOW) == 0,
                          UInt64(childInfo.st_dev) == expected.device else { throw POSIXError(.EPERM) }
                    return (child, try Identity.read(childInfo))
                }
                for (child, identity) in children { try removeEntry(fd, child, identity) }
            }
            guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  UInt64(info.st_dev) == expected.device, info.st_ino == expected.inode else {
                throw DurableFileCopy.Failure.changedSource
            }
            if unlinkat(parent, name, folder ? AT_REMOVEDIR : 0) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }

    static func measure(_ item: URL, device: UInt64, protect: Bool, allocated: Bool) throws -> Int64 {
        var info = stat()
        guard lstat(item.path, &info) == 0, UInt64(info.st_dev) == device else { throw POSIXError(.ENODEV) }
        let directory = info.st_mode & S_IFMT == S_IFDIR
        var bytes = allocated ? Int64(info.st_blocks) * 512 : (directory ? 0 : info.st_size)
        if directory {
            for child in try NativeDirectoryContents.children(of: item, preservingPathBytes: true, check: {}) {
                if protect && protected(child.lastPathComponent) { throw POSIXError(.EPERM) }
                bytes += try measure(child, device: device, protect: protect, allocated: allocated)
            }
        }
        return bytes
    }

    static func validate(_ record: FileUndoRecord) throws {
        let url = record.destination
        guard !record.completed, record.deletionBatchID != nil, let system = record.deletionToSystemTrash else { throw POSIXError(.EPERM) }
        if system {
            guard try DurableTransferQueue.isDeletionInTrash(url) else { throw POSIXError(.EPERM) }
        } else {
            let items = url.deletingLastPathComponent(), stage = items.deletingLastPathComponent()
            let prefix = ".OpenCommanderUndo-"
            guard items.lastPathComponent == "items", stage.lastPathComponent.hasPrefix(prefix),
                  UUID(uuidString: String(stage.lastPathComponent.dropFirst(prefix.count))) != nil,
                  url.lastPathComponent == record.source.lastPathComponent,
                  items.resolvingSymlinksInPath().path == items.standardizedFileURL.path else { throw POSIXError(.EPERM) }
        }
        try record.verifyUnchangedDestination()
    }
}
#endif
