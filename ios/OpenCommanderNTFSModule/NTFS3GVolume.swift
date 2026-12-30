// SPDX-License-Identifier: GPL-2.0-or-later
// Experimental byte-copy FSKit integration. No kernel-offloaded I/O.
import Foundation
import os
import FSKit
import OpenCommanderNTFS

private final class EngineItem: FSItem {
    private(set) var path: String
    private var aliases: Set<String>
    let id: FSItem.Identifier
    let inode: UInt64
    let reference: UInt64
    var directoryVersion: UInt64

    init(path: String, inode: UInt64, reference: UInt64, directoryVersion: UInt64) {
        self.path = path
        self.aliases = [path]
        self.inode = inode
        self.reference = reference
        self.directoryVersion = directoryVersion
        self.id = path == "/" ? .rootDirectory : FSItem.Identifier(rawValue: inode + 16)!
        super.init()
    }

    func remember(_ candidate: String, prefer: Bool = false) {
        aliases.insert(candidate)
        if prefer || path.isEmpty { path = candidate }
    }

    func forget(_ removed: String) {
        aliases.remove(removed)
        if path == removed { path = aliases.sorted().first ?? "" }
    }

    func moveAliases(in oldDirectory: String, to newDirectory: String) {
        let prefix = oldDirectory + "/"
        let affected = aliases.filter { $0.hasPrefix(prefix) }
        for alias in affected {
            let wasSelected = path == alias
            forget(alias)
            remember(newDirectory + String(alias.dropFirst(oldDirectory.count)), prefer: wasSelected)
        }
    }
}

private final class EngineDirectory {
    let consume: (String, nk_dirent) throws -> Bool
    var failure: Error?
    init(consume: @escaping (String, nk_dirent) throws -> Bool) { self.consume = consume }
    func visit(_ entry: nk_dirent) -> Int32 {
        guard let name = entry.name else { failure = POSIXError(.EIO); return 1 }
        do { return try consume(String(cString: name), entry) ? 0 : 1 }
        catch { failure = error; return 1 }
    }
}

final class NTFS3GVolume: FSVolume, FSVolume.Operations, FSVolume.ReadWriteOperations, FSVolume.XattrOperations {
    // The entire operation (engine + item cache) runs on this queue, not merely
    // individual C calls. This prevents rename/read and enumeration races.
    private let queue = DispatchQueue(label: "OpenCommander.NTFS3G")
    private let device: FSKitBlockDevice
    private let readOnly: Bool
    private var engine: OpaquePointer?
    private var items: [UInt64: EngineItem] = [:]
    private var lastDirectoryVersion: UInt64 = 0
    private var closeError: Error?

    deinit {
        // Also release the engine if a failed mount never calls unmount().
        if let engine { _ = nk_umount(engine) }
    }

    init(resource: FSBlockDeviceResource, readOnly: Bool, serial: UInt64) throws {
        self.device = try FSKitBlockDevice(resource: resource)
        self.readOnly = readOnly || !resource.isWritable
        let identifier = UUID(uuidString: String(format: "00000000-0000-4000-8000-%012llX", serial & 0xFFFFFFFFFFFF))!
        super.init(volumeID: FSVolume.Identifier(uuid: identifier), volumeName: FSFileName(string: "OpenCommander NTFS"))
    }

    private func error(_ code: Int32 = errno) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code == 0 ? EIO : code))
    }

    private func check(_ result: Int32) throws {
        if result != 0 { throw error() }
    }

    private func requireItem(_ item: FSItem) throws -> EngineItem {
        guard engine != nil else { throw error(ENXIO) }
        guard let item = item as? EngineItem, items[item.inode] === item, !item.path.isEmpty else { throw error(ESTALE) }
        return item
    }

    private func childPath(_ directory: EngineItem, _ name: FSFileName) throws -> String {
        guard let name = name.string, !name.isEmpty, name != ".", name != "..",
              !name.contains("/"), !name.contains("\0") else { throw error(EINVAL) }
        return directory.path == "/" ? "/\(name)" : "\(directory.path)/\(name)"
    }

    private func stat(_ path: String) throws -> nk_stat {
        var st = nk_stat()
        try check(nk_stat_path(engine, path, &st))
        return st
    }

    private func item(_ path: String) throws -> EngineItem {
        let st = try stat(path)
        if let cached = items[st.inode], cached.reference == st.reference {
            cached.remember(path, prefer: true)
            return cached
        }
        let item = EngineItem(path: path, inode: st.inode, reference: st.reference, directoryVersion: nextDirectoryVersion())
        items[st.inode] = item
        return item
    }

    private func nextDirectoryVersion() -> UInt64 {
        lastDirectoryVersion &+= 1
        if lastDirectoryVersion == 0 { lastDirectoryVersion = 1 }
        return lastDirectoryVersion
    }

    private func invalidateRename(_ item: EngineItem, from source: EngineItem, to destination: EngineItem) {
        source.directoryVersion = nextDirectoryVersion()
        if source !== destination {
            destination.directoryVersion = nextDirectoryVersion()
            // A directory moved to another parent now has a different "..".
            item.directoryVersion = nextDirectoryVersion()
        }
    }

    private static func makeIO(device: FSKitBlockDevice, readOnly: Bool) -> nk_io {
        var io = nk_io()
        io.ctx = Unmanaged.passUnretained(device).toOpaque()
        io.size = Int64(device.size)
        io.readonly = readOnly ? 1 : 0
        io.pread = { ctx, buffer, count, offset in
            guard let ctx, let buffer, count >= 0, offset >= 0, count <= Int64(Int.max) else { return -1 }
            do {
                let device = Unmanaged<FSKitBlockDevice>.fromOpaque(ctx).takeUnretainedValue()
                let data = try device.read(offset: UInt64(offset), length: Int(count))
                data.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: data.count)
                return Int64(data.count)
            } catch { return -1 }
        }
        io.pwrite = { ctx, buffer, count, offset in
            guard let ctx, let buffer, count >= 0, offset >= 0, count <= Int64(Int.max) else { return -1 }
            do {
                let device = Unmanaged<FSKitBlockDevice>.fromOpaque(ctx).takeUnretainedValue()
                try device.write(offset: UInt64(offset), data: Data(bytes: buffer, count: Int(count)))
                return count
            } catch { return -1 }
        }
        io.sync = { ctx in
            guard let ctx else { return -1 }
            do {
                try Unmanaged<FSKitBlockDevice>.fromOpaque(ctx).takeUnretainedValue().synchronize()
                return 0
            } catch { return -1 }
        }
        return io
    }

    /// Same read-only preflight as the writer, before automatic media claiming.
    /// The local device stays alive for the entire synchronous C inspection.
    static func validateAutomaticWriteMount(resource: FSBlockDeviceResource) throws {
        // A probe resource may itself be read-only. Actual write capability is
        // checked on the separately loaded resource, not during recognition.
        let device = try FSKitBlockDevice(resource: resource)
        var io = makeIO(device: device, readOnly: true)
        var report = nk_safety_report()
        var reason = [CChar](repeating: 0, count: 512)
        let result = withExtendedLifetime(device) {
            nk_inspect_io(&io, &report, &reason, reason.count)
        }
        guard result == 0, report.blockers == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EROFS),
                          userInfo: [NSLocalizedDescriptionKey: String(cString: reason)])
        }
    }

    private func open() throws {
        if engine != nil { return }
        var io = Self.makeIO(device: device, readOnly: readOnly)
        var reason = [CChar](repeating: 0, count: 512)
        guard let handle = nk_mount_io(&io, &reason, reason.count) else {
            let code = errno == 0 ? EIO : errno
            let detail = String(cString: reason)
            // Log only fixed bridge categories. Device paths and file names stay private.
            if code == EROFS {
                let category = ["marked dirty", "journal replay", "journal is invalid",
                                "cached metadata", "hibernated", "version is not supported",
                                "metadata could not be read"].first(where: { detail.contains($0) }) ?? "read-only"
                Logger(subsystem: "com.github.niklaus85.OpenCommander.NTFSModuleV2", category: "Mount")
                    .error("NTFS write refused: \(category, privacy: .public)")
            }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                          userInfo: [NSLocalizedDescriptionKey: detail])
        }
        engine = handle
        closeError = nil
    }

    private func close() {
        if let handle = engine {
            if nk_umount(handle) != 0 { closeError = error() }
            engine = nil
            items.removeAll()
        }
    }

    private func perform<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result(catching: work))
            }
        }
    }

    private func performNonThrowing<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: work())
            }
        }
    }

    func activate(options: FSTaskOptions) async throws -> FSItem {
        try await perform { [self] in
            try open()
            var label = [CChar](repeating: 0, count: 1024)
            try check(nk_label(engine, &label, label.count))
            self.name = FSFileName(string: String(cString: label))
            return try item("/")
        }
    }
    func mount(options: FSTaskOptions) async throws { try await perform { [self] in try open() } }
    func unmount() async { await performNonThrowing { [self] in close() } }
    func deactivate(options: FSDeactivateOptions) async throws {
        try await perform { [self] in close(); if let closeError { throw closeError } }
    }
    func synchronize(flags: FSSyncFlags) async throws {
        try await perform { [self] in try check(nk_sync(engine)) }
    }

    var supportedVolumeCapabilities: FSVolume.SupportedCapabilities {
        let caps = FSVolume.SupportedCapabilities()
        caps.caseFormat = .insensitiveCasePreserving
        caps.supportsHardLinks = true
        caps.supportsSymbolicLinks = true
        caps.supportsPersistentObjectIDs = false
        caps.supports64BitObjectIDs = true
        caps.doesNotSupportImmutableFiles = true
        return caps
    }
    var maximumLinkCount: Int { 1023 }
    var maximumNameLength: Int { 255 }
    var maximumFileSize: UInt64 { UInt64(Int64.max) }
    var restrictsOwnershipChanges: Bool { true }
    var truncatesLongNames: Bool { false }
    var volumeStatistics: FSStatFSResult {
        queue.sync {
            let result = FSStatFSResult(fileSystemTypeName: "openntfs")
            var total: Int64 = 0, free: Int64 = 0
            var cluster: Int32 = 4096
            if nk_statvfs(engine, &total, &free, &cluster) == 0 && cluster > 0 {
                result.blockSize = Int(cluster)
                result.ioSize = 1024 * 1024
                result.totalBlocks = UInt64(max(0, total)) / UInt64(cluster)
                result.freeBlocks = UInt64(max(0, free)) / UInt64(cluster)
                result.availableBlocks = result.freeBlocks
            }
            return result
        }
    }

    private func attributes(_ item: EngineItem) throws -> FSItem.Attributes {
        let st = try stat(item.path)
        guard st.reference == item.reference else { throw error(ESTALE) }
        let parentID: FSItem.Identifier = item.path == "/" ? .parentOfRoot :
            try self.item((item.path as NSString).deletingLastPathComponent).id
        return attributes(st, fileID: item.id, parentID: parentID)
    }

    private func attributes(_ st: nk_stat, fileID: FSItem.Identifier,
                            parentID: FSItem.Identifier) -> FSItem.Attributes {
        let a = FSItem.Attributes()
        a.type = st.is_dir != 0 ? .directory : st.is_symlink != 0 ? .symlink : .file
        let mode: UInt32 = st.is_dir != 0 ? 0o040755 : st.is_symlink != 0 ? 0o120777 : 0o100644
        // FSKit can expose a read-only block resource with a writable mount
        // flag. The synthesized permissions must still describe this volume.
        a.mode = readOnly ? mode & ~0o222 : mode
        a.size = UInt64(max(0, st.size)); a.allocSize = UInt64(max(0, st.alloc_size))
        a.fileID = fileID
        a.parentID = parentID
        a.uid = getuid(); a.gid = getgid(); a.linkCount = st.is_dir != 0 ? 1 : st.link_count; a.flags = 0
        a.inhibitKernelOffloadedIO = true
        a.accessTime = timespec(tv_sec: Int(st.atime), tv_nsec: Int(st.atime_nsec))
        a.modifyTime = timespec(tv_sec: Int(st.mtime), tv_nsec: Int(st.mtime_nsec))
        a.changeTime = timespec(tv_sec: Int(st.ctime), tv_nsec: Int(st.ctime_nsec))
        a.birthTime = timespec(tv_sec: Int(st.btime), tv_nsec: Int(st.btime_nsec))
        return a
    }
    func attributes(_ request: FSItem.GetAttributesRequest, of item: FSItem) async throws -> FSItem.Attributes {
        try await perform { [self] in try attributes(requireItem(item)) }
    }
    private func apply(_ request: FSItem.SetAttributesRequest, to item: EngineItem, allowSize: Bool = true) throws {
        if readOnly { throw error(EROFS) }
        var times = nk_times()
        func converted(_ value: timespec) throws -> nk_timestamp {
            guard value.tv_nsec >= 0, value.tv_nsec < 1_000_000_000 else { throw error(EINVAL) }
            return nk_timestamp(seconds: Int64(value.tv_sec), nanoseconds: Int32(value.tv_nsec))
        }
        if request.isValid(.accessTime) { times.access = try converted(request.accessTime); times.valid |= UInt32(NK_TIME_ACCESS) }
        if request.isValid(.modifyTime) { times.modify = try converted(request.modifyTime); times.valid |= UInt32(NK_TIME_MODIFY) }
        if request.isValid(.changeTime) { times.change = try converted(request.changeTime); times.valid |= UInt32(NK_TIME_CHANGE) }
        if request.isValid(.birthTime) { times.birth = try converted(request.birthTime); times.valid |= UInt32(NK_TIME_BIRTH) }
        // Reject an overflowing/invalid date before a combined size request
        // can change file contents. The C validation performs no device I/O.
        try check(nk_validate_times(&times))
        if allowSize, request.isValid(.size) {
            guard request.size <= UInt64(Int64.max) else { throw error(EFBIG) }
            try check(nk_truncate(engine, item.path, Int64(request.size)))
            request.consumedAttributes.insert(.size)
        }
        if times.valid != 0 {
            try check(nk_set_times(engine, item.path, &times))
            for attribute: FSItem.Attribute in [.accessTime, .modifyTime, .changeTime, .birthTime] where request.isValid(attribute) {
                request.consumedAttributes.insert(attribute)
            }
        }
        // Unsupported ownership attributes remain unconsumed; never claim
        // that a metadata update persisted when the engine has not applied it.
    }
    func setAttributes(_ request: FSItem.SetAttributesRequest, on item: FSItem) async throws -> FSItem.Attributes {
        try await perform { [self] in
            let item = try requireItem(item)
            try apply(request, to: item)
            return try attributes(item)
        }
    }

    private func storedName(_ name: FSFileName, in directory: EngineItem) throws -> FSFileName {
        _ = try childPath(directory, name)
        guard let requested = name.string else { throw error(EINVAL) }
        // The bridge emits decomposed UTF-8, which can expand a stored name.
        var spelling = [CChar](repeating: 0, count: 4096)
        let capacity = spelling.count
        try check(nk_lookup_name(engine, directory.path, requested, &spelling, capacity))
        return FSFileName(string: String(cString: spelling))
    }

    private func namedPath(_ name: FSFileName, in directory: EngineItem, referencing item: EngineItem) throws -> String {
        let path = try childPath(directory, storedName(name, in: directory))
        guard try stat(path).reference == item.reference else { throw error(ESTALE) }
        return path
    }

    func lookupItem(named name: FSFileName, inDirectory directory: FSItem) async throws -> (FSItem, FSFileName) {
        try await perform { [self] in
            let directory = try requireItem(directory)
            let stored = try storedName(name, in: directory)
            return (try item(childPath(directory, stored)), stored)
        }
    }

    func enumerateDirectory(_ directory: FSItem, startingAt cookie: FSDirectoryCookie,
                            verifier: FSDirectoryVerifier, attributes request: FSItem.GetAttributesRequest?,
                            packer: FSDirectoryEntryPacker) async throws -> FSDirectoryVerifier {
        try await perform { [self] in
            let directory = try requireItem(directory)
            let current = FSDirectoryVerifier(rawValue: directory.directoryVersion)
            if cookie.rawValue != FSDirectoryCookie.initial.rawValue && verifier.rawValue != current.rawValue {
                throw NSError(domain: NSPOSIXErrorDomain, code: FSError.Code.invalidDirectoryCookie.rawValue)
            }
            // Cookies 1/2 cover synthetic dot entries; >=3 wrap native opaque
            // byte positions. Never buffer the entire directory to serve a page.
            if request == nil {
                if cookie.rawValue == 0 && !packer.packEntry(name: FSFileName(string: "."), itemType: .directory,
                    itemID: directory.id, nextCookie: FSDirectoryCookie(rawValue: 1), attributes: nil) {
                    return current
                }
                if cookie.rawValue < 2 {
                    let parent = try item(directory.path == "/" ? "/" : (directory.path as NSString).deletingLastPathComponent)
                    if !packer.packEntry(name: FSFileName(string: ".."), itemType: .directory, itemID: parent.id,
                        nextCookie: FSDirectoryCookie(rawValue: 2), attributes: nil) { return current }
                }
            }
            let collector = EngineDirectory { [self] name, entry in
                let filename = FSFileName(string: name)
                _ = try childPath(directory, filename)
                guard entry.next_cookie <= UInt64.max - 3, entry.inode <= UInt64.max - 16,
                      let id = FSItem.Identifier(rawValue: entry.inode + 16) else { throw error(EOVERFLOW) }
                let attrs: FSItem.Attributes?
                if request != nil {
                    guard let st = entry.attributes?.pointee, st.inode == entry.inode else { throw error(EIO) }
                    attrs = attributes(st, fileID: id, parentID: directory.id)
                } else {
                    attrs = nil
                }
                let type: FSItem.ItemType = entry.is_dir != 0 ? .directory : entry.is_symlink != 0 ? .symlink : .file
                return packer.packEntry(name: filename, itemType: type,
                    itemID: id, nextCookie: FSDirectoryCookie(rawValue: entry.next_cookie + 3), attributes: attrs)
            }
            let nativeCookie = cookie.rawValue >= 3 ? cookie.rawValue - 3 : 0
            let result = nk_list_directory_page(engine, directory.path, nativeCookie, request == nil ? 0 : 1, { ctx, entry in
                guard let ctx, let entry else { return 1 }
                return Unmanaged<EngineDirectory>.fromOpaque(ctx).takeUnretainedValue().visit(entry.pointee)
            }, Unmanaged.passUnretained(collector).toOpaque())
            if let failure = collector.failure { throw failure }
            try check(result)
            return current
        }
    }
    private func createEntry(named name: FSFileName, in directory: FSItem, attributes request: FSItem.SetAttributesRequest,
                             allowSize: Bool = true, create: (EngineItem, String) throws -> Void) throws -> (FSItem, FSFileName) {
        let directory = try requireItem(directory)
        let path = try childPath(directory, name)
        guard let nameString = name.string else { throw error(EINVAL) }
        try create(directory, nameString)
        directory.directoryVersion = nextDirectoryVersion()
        let child: EngineItem
        do {
            child = try item(path)
        } catch {
            if nk_delete(engine, path) != 0 { throw self.error(EIO) }
            throw error
        }
        do { try apply(request, to: child, allowSize: allowSize) }
        catch {
            // If rollback fails, report that failure instead of hiding a leftover entry.
            if nk_delete(engine, path) != 0 { throw self.error(EIO) }
            items.removeValue(forKey: child.inode)
            throw error
        }
        return (child, name)
    }

    func createItem(named name: FSFileName, type: FSItem.ItemType, inDirectory directory: FSItem,
                    attributes request: FSItem.SetAttributesRequest) async throws -> (FSItem, FSFileName) {
        try await perform { [self] in
            guard type == .file || type == .directory else { throw error(ENOTSUP) }
            return try createEntry(named: name, in: directory, attributes: request) { parent, name in
                try check(type == .directory ? nk_mkdir(engine, parent.path, name) : nk_create(engine, parent.path, name))
            }
        }
    }
    func removeItem(_ item: FSItem, named name: FSFileName, fromDirectory directory: FSItem) async throws {
        try await perform { [self] in
            let item = try requireItem(item)
            let parent = try requireItem(directory)
            let path = try namedPath(name, in: parent, referencing: item)
            let attributes = try stat(path)
            try check(nk_delete(engine, path))
            item.forget(path)
            if attributes.is_dir != 0 || attributes.link_count <= 1 {
                items.removeValue(forKey: item.inode)
            }
            parent.directoryVersion = nextDirectoryVersion()
        }
    }
    func renameItem(_ source: FSItem, inDirectory sourceDirectory: FSItem, named sourceName: FSFileName,
                    to destinationName: FSFileName, inDirectory destinationDirectory: FSItem,
                    overItem: FSItem?) async throws -> FSFileName {
        try await perform { [self] in
            let source = try requireItem(source), destination = try requireItem(destinationDirectory)
            let parent = try requireItem(sourceDirectory)
            let oldPath = try namedPath(sourceName, in: parent, referencing: source)
            let newPath = try childPath(destination, destinationName)
            guard let newName = destinationName.string else { throw error(EINVAL) }
            let replaced = try overItem.map(requireItem)
            let replacedPath = try replaced.map { try namedPath(destinationName, in: destination, referencing: $0) }
            let replacedAttributes = try replacedPath.map(stat)
            var recovery = [CChar](repeating: 0, count: 4096)
            let result = nk_move(engine, oldPath, destination.path, newName, overItem == nil ? 0 : 1, &recovery, recovery.count)
            let failure = result == 0 ? nil : error()
            invalidateRename(source, from: parent, to: destination)
            if let failure {
                if (try? stat(oldPath).reference) != source.reference { source.forget(oldPath) }
                if let replaced, let replacedPath, (try? stat(replacedPath).reference) != replaced.reference {
                    replaced.forget(replacedPath)
                }
                let recoveryPath = String(cString: recovery)
                if !recoveryPath.isEmpty {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO), userInfo: [NSLocalizedDescriptionKey:
                        "Rename incomplete. Preserved data: \(recoveryPath). Stop using the volume and recover this file."])
                }
                throw failure
            }
            if let replaced, replaced !== source, let replacedPath, let replacedAttributes {
                replaced.forget(replacedPath)
                if replacedAttributes.is_dir != 0 || replacedAttributes.link_count <= 1 {
                    items.removeValue(forKey: replaced.inode)
                }
            }
            let storedDestination = try storedName(destinationName, in: destination)
            let actualDestination = try childPath(destination, storedDestination)
            // Renaming one name over a second hard link to the same inode
            // succeeds as a no-op. Retain both names in that case.
            let unchangedSource = try? namedPath(sourceName, in: parent, referencing: source)
            if unchangedSource?.utf8.elementsEqual(oldPath.utf8) != true {
                source.forget(oldPath)
                for item in items.values where item !== source {
                    item.moveAliases(in: oldPath, to: actualDestination)
                }
            }
            source.remember(actualDestination, prefer: true)
            return storedDestination
        }
    }
    func reclaimItem(_ item: FSItem) async throws {
        await performNonThrowing { [self] in
            if let item = item as? EngineItem, items[item.inode] === item { items.removeValue(forKey: item.inode) }
        }
    }
    func read(from item: FSItem, at offset: off_t, length: Int, into buffer: FSMutableFileDataBuffer) async throws -> Int {
        try await perform { [self] in
            let item = try requireItem(item)
            guard offset >= 0, length >= 0 else { throw error(EINVAL) }
            let count = buffer.withUnsafeMutableBytes { nk_read(engine, item.path, Int64(offset), Int64(min(length, $0.count)), $0.baseAddress) }
            guard count >= 0 else { throw error() }
            return Int(count)
        }
    }
    func write(contents: Data, to item: FSItem, at offset: off_t) async throws -> Int {
        try await perform { [self] in
            let item = try requireItem(item)
            guard offset >= 0 else { throw error(EINVAL) }
            let count = contents.withUnsafeBytes { nk_write(engine, item.path, Int64(offset), Int64($0.count), $0.baseAddress) }
            guard count >= 0 else { throw error() }
            return Int(count)
        }
    }
    func readSymbolicLink(_ item: FSItem) async throws -> FSFileName {
        try await perform { [self] in
            let item = try requireItem(item)
            var target = [CChar](repeating: 0, count: Int(PATH_MAX))
            let capacity = target.count
            try check(nk_readlink(engine, item.path, &target, capacity))
            let bytes = target.withUnsafeBytes { Data($0.prefix { $0 != 0 }) }
            return FSFileName(data: bytes)
        }
    }

    func createSymbolicLink(named name: FSFileName, inDirectory directory: FSItem,
                           attributes: FSItem.SetAttributesRequest, linkContents: FSFileName) async throws -> (FSItem, FSFileName) {
        try await perform { [self] in
            guard let target = linkContents.string, !target.isEmpty, !target.contains("\0") else {
                throw error(EINVAL)
            }
            return try createEntry(named: name, in: directory, attributes: attributes, allowSize: false) { parent, name in
                try check(nk_symlink(engine, parent.path, name, target))
            }
        }
    }
    func createLink(to item: FSItem, named name: FSFileName, inDirectory directory: FSItem) async throws -> FSFileName {
        try await perform { [self] in
            let item = try requireItem(item), directory = try requireItem(directory)
            _ = try childPath(directory, name)
            guard let nameString = name.string else { throw error(EINVAL) }
            try check(nk_hardlink(engine, item.path, item.reference, directory.path, nameString))
            directory.directoryVersion = nextDirectoryVersion()
            let stored = try storedName(name, in: directory)
            item.remember(try childPath(directory, stored))
            return stored
        }
    }

    private static let publicationClaim = "com.opencommander.publication-claim"

    // Leave other names to macOS's existing attribute handling, including
    // the AppleDouble metadata of copies started with earlier extensions.
    func supportedXattrNames(for item: FSItem) -> [FSFileName] {
        [FSFileName(string: Self.publicationClaim)]
    }

    private func readPublicationClaim(_ item: EngineItem) throws -> Data? {
        var data = Data(count: Int(NK_PUBLICATION_CLAIM_SIZE))
        let result = data.withUnsafeMutableBytes {
            nk_publication_claim(engine, item.path, item.reference, Int32(NK_CLAIM_READ), $0.baseAddress, $0.count)
        }
        if result != 0 && (errno == ENOATTR || errno == ENOTSUP) { return nil }
        try check(result)
        return data
    }

    func xattr(named name: FSFileName, of item: FSItem) async throws -> Data {
        try await perform { [self] in
            guard name.string == Self.publicationClaim else { throw error(ENOTSUP) }
            guard let data = try readPublicationClaim(requireItem(item)) else { throw error(ENOATTR) }
            return data
        }
    }

    func xattrs(of item: FSItem) async throws -> [FSFileName] {
        try await perform { [self] in
            let claim = try readPublicationClaim(requireItem(item))
            return claim == nil ? [] : [FSFileName(string: Self.publicationClaim)]
        }
    }

    func setXattr(named name: FSFileName, to value: Data?, on item: FSItem,
                  policy: FSVolume.SetXattrPolicy) async throws {
        try await perform { [self] in
            guard name.string == Self.publicationClaim else { throw error(ENOTSUP) }
            let item = try requireItem(item)
            let operation: Int
            switch policy {
            case .alwaysSet: operation = Int(NK_CLAIM_SET)
            case .mustCreate: operation = Int(NK_CLAIM_CREATE)
            case .mustReplace: operation = Int(NK_CLAIM_REPLACE)
            case .delete:
                try check(nk_publication_claim(engine, item.path, item.reference, Int32(NK_CLAIM_DELETE), nil, 0))
                return
            @unknown default: throw error(EINVAL)
            }
            guard var data = value, data.count == Int(NK_PUBLICATION_CLAIM_SIZE) else { throw error(EINVAL) }
            try data.withUnsafeMutableBytes {
                try check(nk_publication_claim(engine, item.path, item.reference, Int32(operation), $0.baseAddress, $0.count))
            }
        }
    }
}
