#if os(macOS) || targetEnvironment(macCatalyst)
import Foundation
import Darwin

/// A private single-owner store. All publication is through the held directory
/// descriptor, with file/directory fsync; symlink/hardlink/permission corruption
/// is refused rather than repaired or overwritten silently.
final class CommanderPrivateStore {
    enum Failure: Int, CustomNSError {
        case store = 0
        case spaceBeforePublication = 1

        static let errorDomain = "OpenCommander.CommanderPrivateStore.Failure"
        var errorCode: Int { rawValue }
    }
    private let checkpoint: ((String) throws -> Void)?
    private let root: URL
    private let directory: Int32
    private let lock: Int32
    private let device: UInt64
    private let inode: UInt64
    init(_ supplied: URL, reportSpaceBeforePublication: Bool = false, checkpoint: ((String) throws -> Void)? = nil) throws {
        self.checkpoint = checkpoint
        guard supplied.isFileURL, supplied.path.hasPrefix("/"), !supplied.path.contains("\0"),
              !supplied.pathComponents.contains("..") else { throw Failure.store }
        var physical = supplied.path
        for alias in ["/tmp", "/var", "/etc"] {
            if physical == alias || physical.hasPrefix(alias + "/") { physical = "/private" + physical; break }
        }
        let root = URL(fileURLWithPath: physical, isDirectory: true)
        self.root = root
        func creationFailure() -> Failure {
            reportSpaceBeforePublication && (errno == ENOSPC || errno == EDQUOT) ? .spaceBeforePublication : .store
        }
        var descriptor = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw Failure.store }
        do {
            for component in root.pathComponents.dropFirst() {
                var child = openat(descriptor, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if child < 0 && errno == ENOENT {
                    guard mkdirat(descriptor, component, 0o700) == 0 || errno == EEXIST else { throw creationFailure() }
                    child = openat(descriptor, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                }
                guard child >= 0 else { throw Failure.store }
                close(descriptor); descriptor = child
            }
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw Failure.store }
            let lease = openat(descriptor, "store.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard lease >= 0 else { throw creationFailure() }
            guard fstat(lease, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1,
                  info.st_mode & 0o077 == 0, flock(lease, LOCK_EX | LOCK_NB) == 0 else {
                close(lease); throw Failure.store
            }
            guard fstat(descriptor, &info) == 0 else { close(lease); throw Failure.store }
            directory = descriptor; lock = lease; device = UInt64(info.st_dev); inode = UInt64(info.st_ino)
        } catch { close(descriptor); throw error }
    }
    deinit { close(lock); close(directory) }
    private func check() throws {
        var info = stat()
        guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              UInt64(info.st_dev) == device, UInt64(info.st_ino) == inode,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw Failure.store }
    }
    private func validName(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", name != "store.lock", !name.hasPrefix(".next-"), !name.contains("/"), !name.contains("\0"), name.utf8.count <= 255 else { throw Failure.store }
    }
    func read(_ name: String, maximum: Int, allowingLegacyReadPermissions: Bool = false) throws -> Data? {
        try check(); try validName(name)
        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw Failure.store }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_nlink == 1, info.st_mode & (allowingLegacyReadPermissions ? 0o033 : 0o077) == 0,
              info.st_size >= 0, info.st_size <= maximum else { throw Failure.store }
        var data = Data(count: Int(info.st_size))
        try data.withUnsafeMutableBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let n = Darwin.read(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw Failure.store }; offset += n
            }
        }
        return data
    }
    func write(_ data: Data, name: String, maximum: Int, reportSpaceBeforePublication: Bool = false,
               allowingLegacyReadPermissions: Bool = false) throws {
        try check(); try validName(name); guard data.count <= maximum else { throw Failure.store }
        _ = try read(name, maximum: maximum, allowingLegacyReadPermissions: allowingLegacyReadPermissions)
        let pending = ".next-" + UUID().uuidString
        let fd = openat(directory, pending, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        func unpublishedFailure() -> Failure {
            reportSpaceBeforePublication && (errno == ENOSPC || errno == EDQUOT) ? .spaceBeforePublication : .store
        }
        guard fd >= 0 else { throw unpublishedFailure() }
        defer { close(fd); unlinkat(directory, pending, 0) }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let n = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw n < 0 ? unpublishedFailure() : Failure.store }; offset += n
            }
        }
        guard fsync(fd) == 0 else { throw unpublishedFailure() }
        try checkpoint?("file-synced")
        try check()
        guard renameat(directory, pending, directory, name) == 0 else { throw unpublishedFailure() }
        try checkpoint?("published")
        guard fsync(directory) == 0 else { throw Failure.store }
        try checkpoint?("directory-synced")
    }
    /// Inspect a directory beneath this store without creating a lock file in
    /// its user-controlled namespace (a valid payload can itself be store.lock).
    func validateDirectory(_ relative: String) throws {
        try check()
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard relative.utf8.count <= 8192, (1...100).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }) else { throw Failure.store }
        var current = openat(directory, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard current >= 0 else { throw Failure.store }
        defer { close(current) }
        for part in parts {
            let next = openat(current, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw Failure.store }; close(current); current = next
        }
        try check()
    }
    func validateRoot() throws { try check() }
    /// Retire only the exact private metadata we validated. Claim the entry
    /// first so a concurrent replacement is restored/retained, never unlinked
    /// merely because it reused the original filename.
    func removeMatching(_ name: String, data: Data, maximum: Int) throws {
        try check(); try validName(name)
        guard let current = try read(name, maximum: maximum) else { return }
        guard current == data else { throw Failure.store }
        try checkpoint?("remove-validated")
        let retired = ".retired-" + UUID().uuidString
        guard renameatx_np(directory, name, directory, retired, UInt32(RENAME_EXCL)) == 0 else { throw Failure.store }
        do {
            try checkpoint?("remove-claimed")
            guard try read(retired, maximum: maximum) == data else { throw Failure.store }
            try check()
            guard unlinkat(directory, retired, 0) == 0, fsync(directory) == 0 else { throw Failure.store }
        } catch {
            _ = renameatx_np(directory, retired, directory, name, UInt32(RENAME_EXCL))
            _ = fsync(directory)
            throw error
        }
    }
    /// Give an immutable, privately staged payload its provider nonce name
    /// without copying large files again. Both roots and every traversed source
    /// directory stay descriptor-bound; symlink/path replacement cannot redirect
    /// the link outside the destination store.
    func linkFile(_ relative: String, from source: CommanderPrivateStore, name: String) throws -> URL {
        try check(); try source.check(); try validName(name)
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard relative.utf8.count <= 8192, (1...100).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }) else { throw Failure.store }
        var parent = openat(source.directory, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw Failure.store }
        defer { close(parent) }
        for component in parts.dropLast() {
            let next = openat(parent, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw Failure.store }; close(parent); parent = next
        }
        let payload = openat(parent, parts.last!, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard payload >= 0 else { throw Failure.store }
        defer { close(payload) }
        var original = stat()
        guard fstat(payload, &original) == 0, original.st_mode & S_IFMT == S_IFREG,
              original.st_uid == geteuid() else { throw Failure.store }
        let linked = linkat(parent, parts.last!, directory, name, 0) == 0
        guard linked || errno == EEXIST else { throw Failure.store }
        var accepted = false
        defer {
            if linked && !accepted {
                var current = stat()
                if fstatat(directory, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                   current.st_dev == original.st_dev, current.st_ino == original.st_ino { _ = unlinkat(directory, name, 0) }
            }
        }
        var cached = stat(), namedSource = stat()
        guard fstatat(directory, name, &cached, AT_SYMLINK_NOFOLLOW) == 0,
              fstatat(parent, parts.last!, &namedSource, AT_SYMLINK_NOFOLLOW) == 0,
              [cached, namedSource].allSatisfy({ $0.st_mode & S_IFMT == S_IFREG && $0.st_dev == original.st_dev && $0.st_ino == original.st_ino }),
              fsync(payload) == 0, fsync(directory) == 0 else { throw Failure.store }
        try check(); try source.check()
        accepted = true
        return root.appendingPathComponent(name)
    }

}
#endif
