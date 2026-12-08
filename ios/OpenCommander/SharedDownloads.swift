#if os(iOS) && !targetEnvironment(macCatalyst)
import Foundation
import Darwin

/// The extension publishes complete batches; the app is the only process
/// that moves them into its Files-visible Documents folder.
enum SharedDownloads {
    static let group = "group.com.github.niklaus85.OpenCommander"
    static let maximumItems = 32
    private static let manager = FileManager.default

    enum Failure: Error { case unavailable, invalidFile, invalidLink }

    static func inbox() throws -> URL {
        guard let groupURL = manager.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw Failure.unavailable
        }
        return groupURL.appendingPathComponent("SharedDownloads", isDirectory: true)
    }

    static func downloads(in documents: URL) -> URL {
        documents.appendingPathComponent("Downloads", isDirectory: true)
    }

    static func createStage(in inbox: URL) throws -> URL {
        try manager.createDirectory(at: inbox, withIntermediateDirectories: true)
        // An extension terminated by iOS may leave an unpublished stage.
        let expiry = Date().addingTimeInterval(-86_400)
        for entry in (try? manager.contentsOfDirectory(at: inbox, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            where entry.lastPathComponent.hasPrefix(".stage-") {
            if let changed = try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               changed < expiry { try? manager.removeItem(at: entry) }
        }
        let stage = inbox.appendingPathComponent(".stage-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: stage, withIntermediateDirectories: false)
        return stage
    }

    static func publish(_ stage: URL) throws -> URL {
        let batch = stage.deletingLastPathComponent()
            .appendingPathComponent(String(stage.lastPathComponent.dropFirst(".stage-".count)), isDirectory: true)
        try manager.moveItem(at: stage, to: batch)
        return batch
    }

    static func copyFile(_ source: URL, named name: String, to folder: URL) throws -> URL {
        try requireRegularFile(source)
        let temporary = folder.appendingPathComponent(".copy-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: temporary) }
        // Providers may hand out a short-lived URL, so complete the copy
        // before leaving their callback.
        try manager.copyItem(at: source, to: temporary)
        return try moveWithoutReplacing(temporary, named: safeName(name), to: folder)
    }

    struct ImportResult {
        var files: [URL] = []
        var failed = false
    }

    static func importPending(from inbox: URL, into downloads: URL) throws -> ImportResult {
        let batches: [URL]
        do {
            batches = try manager.contentsOfDirectory(at: inbox, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                    options: .skipsHiddenFiles)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return ImportResult() }
        var result = ImportResult()
        for batch in batches.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard UUID(uuidString: batch.lastPathComponent) != nil,
                  let properties = try? batch.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  properties.isDirectory == true, properties.isSymbolicLink != true else { continue }
            do {
                let files = try manager.contentsOfDirectory(at: batch, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                try manager.createDirectory(at: downloads, withIntermediateDirectories: true)
                let location = try downloads.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard location.isDirectory == true, location.isSymbolicLink != true else { throw Failure.invalidFile }
                for file in files.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                    do {
                        try requireRegularFile(file)
                        result.files.append(try moveWithoutReplacing(file, named: file.lastPathComponent, to: downloads))
                    } catch { result.failed = true }
                }
                if try manager.contentsOfDirectory(atPath: batch.path).isEmpty {
                    try manager.removeItem(at: batch)
                }
            } catch { result.failed = true }
        }
        return result
    }

    static func permitsDownload(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false && url.user == nil && url.password == nil
    }

    private static func requireRegularFile(_ url: URL) throws {
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard properties.isRegularFile == true, properties.isSymbolicLink != true else { throw Failure.invalidFile }
    }

    private static func safeName(_ name: String) -> String {
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:*?\"<>|"))
        let replaced = name.unicodeScalars.map { forbidden.contains($0) ? "_" : String($0) }.joined()
        let trimmed = String(replaced.trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { $0 == "." }))
        let safe = trimmed.isEmpty ? "Download" : trimmed
        // Keep room for a numeric collision suffix and preserve the extension.
        guard safe.utf8.count > 232 else { return safe }
        let ext = (safe as NSString).pathExtension
        let suffix = !ext.isEmpty && ext.utf8.count <= 24 ? ".\(ext)" : ""
        var prefix = ""
        for character in safe {
            if prefix.utf8.count + String(character).utf8.count + suffix.utf8.count > 232 { break }
            prefix.append(character)
        }
        return (prefix.isEmpty ? "Download" : prefix) + suffix
    }

    private static func moveWithoutReplacing(_ source: URL, named name: String, to folder: URL) throws -> URL {
        let ext = (name as NSString).pathExtension
        let base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        for index in 0..<10_000 {
            let suffix = ext.isEmpty ? "" : ".\(ext)"
            let candidate = index == 0 ? name : "\(base) (\(index))\(suffix)"
            let destination = folder.appendingPathComponent(candidate)
            let error: Int32 = source.withUnsafeFileSystemRepresentation { from in
                destination.withUnsafeFileSystemRepresentation { to in
                    renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
                }
            }
            if error == 0 { return destination }
            if error == EEXIST { continue }
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
        throw Failure.invalidFile
    }
}
#endif
