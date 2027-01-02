import Foundation
import Darwin
import CryptoKit

/// Metadata first. Only read a payload if another distinct entry might match.
enum DuplicateSearch {
    enum Key: Hashable {
        case local(dev_t, ino_t)
        case online(String, String)
    }
    struct File {
        let key: Key
        let name: String
        let path: String
        let size: Int64?
        let digest: @MainActor () async throws -> Data
        let reveal: @MainActor () -> Void
    }
    struct Listing {
        var files: [File] = []
        var warnings: [String] = []
    }
    struct Result {
        var groups: [[File]] = []
        var warnings: [String] = []
    }

    @MainActor static func find(_ listing: Listing, reference: File? = nil,
                                progress: (Int, Int) -> Void) async throws -> Result {
        var result = Result(warnings: listing.warnings)
        var seen = Set<Key>()
        if let reference { seen.insert(reference.key) }
        let files = listing.files.filter { seen.insert($0.key).inserted }
        let counts = Dictionary(grouping: files, by: \.size)
        let candidates = files.filter { file in
            if let reference { return reference.size == nil || file.size == nil || file.size == reference.size }
            return files.count > 1 && (counts[nil] != nil || (counts[file.size]?.count ?? 0) > 1)
        }
        try Task.checkCancellation()
        guard !candidates.isEmpty else { return result }
        var matches = [Data: [File]]()
        let target = try await reference?.digest()
        if let target, let reference { matches[target] = [reference] }
        for (index, file) in candidates.enumerated() {
            try Task.checkCancellation()
            if index % 25 == 0 || index + 1 == candidates.count { progress(index + 1, candidates.count) }
            do {
                let hash = try await file.digest()
                if target == nil || hash == target { matches[hash, default: []].append(file) }
            } catch is CancellationError { throw CancellationError() }
            catch { result.warnings.append(file.path + " — " + error.localizedDescription) }
        }
        try Task.checkCancellation()
        result.groups = matches.values.filter { $0.count > 1 }.map { group in
            group.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }.sorted { ($0.first?.path ?? "") < ($1.first?.path ?? "") }
        return result
    }

    private struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: Int64
        let seconds: Int
        let nanos: Int
        let changed: Int
        let changeNanos: Int
        init(_ s: stat) {
            device = s.st_dev; inode = s.st_ino; size = s.st_size
            seconds = s.st_mtimespec.tv_sec; nanos = s.st_mtimespec.tv_nsec
            changed = s.st_ctimespec.tv_sec; changeNanos = s.st_ctimespec.tv_nsec
        }
    }
    private static func stamp(_ url: URL) throws -> Stamp? {
        var s = stat()
        guard lstat(url.path, &s) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return (s.st_mode & S_IFMT) == S_IFREG ? Stamp(s) : nil
    }
    static func local(_ url: URL, reveal: @escaping @MainActor () -> Void) throws -> File? {
        guard let original = try stamp(url) else { return nil }
        return File(key: .local(original.device,original.inode), name: url.lastPathComponent,
                    path: url.path, size: original.size, digest: {
            try await hash(url, expected: original)
        }, reveal: reveal)
    }
    static func downloaded(_ url: URL, size: Int64?) async throws -> Data {
        guard let info = try stamp(url), size == nil || info.size == size else { throw CocoaError(.fileReadCorruptFile) }
        return try await hash(url, expected: info)
    }
    private static func hash(_ url: URL, expected: Stamp) async throws -> Data {
        try Task.checkCancellation()
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, expected == Stamp(info) else { throw CocoaError(.fileReadUnknown) }
        var hash = SHA256(), length: Int64 = 0
        while true {
            try Task.checkCancellation()
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hash.update(data: chunk); length += Int64(chunk.count)
        }
        guard length == expected.size, try stamp(url) == expected else { throw CocoaError(.fileReadUnknown) }
        return Data(hash.finalize())
    }
}
