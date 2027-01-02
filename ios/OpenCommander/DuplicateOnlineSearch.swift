#if targetEnvironment(macCatalyst) || os(macOS)
import Foundation

extension DuplicateSearch {
    @MainActor static func online(_ item: OneDriveItem, client: any CommanderOnlineClient,
                                  location: String, path: String, reveal: @escaping @MainActor () -> Void) -> File {
        let size = item.size.flatMap { $0 >= 0 ? $0 : nil }
        return File(key: .online(location, item.providerID ?? item.id), name: item.name, path: path,
                    size: size, digest: {
            try Task.checkCancellation()
            let url = try await client.downloadListedVersion(item)
            // Only remove this download and its empty staging directory.
            defer {
                try? FileManager.default.removeItem(at: url)
                _ = rmdir(url.deletingLastPathComponent().path)
            }
            return try await downloaded(url, size: size)
        }, reveal: reveal)
    }
}
#endif
