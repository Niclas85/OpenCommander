import Foundation
import Darwin
#if os(macOS)
import DiskArbitration
import CryptoKit
#endif

/// The directory observed while preparing a user-selected transfer.
struct FileDropDestination: Equatable, Sendable {
    let url: URL
    private let device: dev_t
    private let inode: ino_t
    private let birthSeconds: Int
    private let birthNanoseconds: Int

    init?(_ url: URL) {
        var info = stat()
        guard url.isFileURL, url.path.withCString({ stat($0, &info) }) == 0,
              info.st_mode & S_IFMT == S_IFDIR else { return nil }
        self.url = url
        device = info.st_dev
        inode = info.st_ino
        birthSeconds = info.st_birthtimespec.tv_sec
        birthNanoseconds = info.st_birthtimespec.tv_nsec
    }

    func matches(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFDIR && info.st_dev == device && info.st_ino == inode &&
            info.st_birthtimespec.tv_sec == birthSeconds && info.st_birthtimespec.tv_nsec == birthNanoseconds
    }

    func matchesDirectory(_ candidate: URL) -> Bool {
        var info = stat()
        return candidate.isFileURL && candidate.path.withCString { stat($0, &info) } == 0 && matches(info)
    }

    var isCurrent: Bool { matchesDirectory(url) }
}

/// Mount-session UUIDs can change for FSKit NTFS. Prefer a read-only NTFS boot
/// serial/geometry identity, or the kernel's stable partition UUID when available.
/// No raw writes, mounts, elevation, scans of other disks or shell commands.
enum VolumeIdentity {
    static func token(at url: URL) throws -> String? {
#if targetEnvironment(macCatalyst)
        if let identity = DesktopBridge.shared?.stableVolumeIdentity(url) { return identity }
#elseif os(macOS)
        if let identity = nativeToken(at: url) { return identity }
#endif
        return try url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }
    static func matches(_ expected: String, at url: URL) throws -> Bool {
        if expected.hasPrefix("ntfs:") || expected.hasPrefix("partition:") { return try token(at: url) == expected }
        // Version-one checkpoints stored the reported UUID. Never silently
        // adopt a changed identity when the older record cannot prove equivalence.
        return try url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString == expected
    }

    static func loopbackNFSExport(at url: URL) -> String? {
#if targetEnvironment(macCatalyst)
        DesktopBridge.shared?.loopbackNFSExportIdentity(url)
#elseif os(macOS)
        nativeLoopbackNFSExport(at: url)
#else
        nil
#endif
    }

    static func loopbackNFSServerPort(at url: URL) -> UInt16? {
#if targetEnvironment(macCatalyst)
        DesktopBridge.shared?.loopbackNFSServerPort(url)?.uint16Value
#elseif os(macOS)
        nativeLoopbackNFSServerPort(at: url)
#else
        nil
#endif
    }

    /// Validate the recorded target before the first write. Anchor lock
    /// creation to the inspected directory even if its path is redirected.
    static func openVerifiedStageLock(_ stage: URL, named name: String, validate: (stat) throws -> Void) throws -> Int32 {
        let directory = open(stage.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(directory) }
        var opened = stat(), current = stat()
        guard fstat(directory, &opened) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try validate(opened)
        guard lstat(stage.path, &current) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard current.st_mode & S_IFMT == S_IFDIR, current.st_dev == opened.st_dev,
              current.st_ino == opened.st_ino else { throw CocoaError(.fileWriteInvalidFileName) }
        let lock = openat(directory, name, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var info = stat()
        guard fstat(lock, &info) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            close(lock)
            throw error
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_dev == opened.st_dev else {
            close(lock)
            throw CocoaError(.fileWriteInvalidFileName)
        }
        return lock
    }
#if os(macOS)
    private struct NFSMount: Equatable, Hashable {
        let path: String
        let source: String
        let session: Data
        let owner: uid_t

        init?(_ url: URL) {
            var info = statfs()
            guard statfs(url.path, &info) == 0 else { return nil }
            self.init(info)
        }

        private init?(_ info: statfs) {
            guard withUnsafeBytes(of: info.f_fstypename, { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }) == "nfs" else { return nil }
            path = withUnsafeBytes(of: info.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            source = withUnsafeBytes(of: info.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            session = withUnsafeBytes(of: info.f_fsid) { Data($0) }
            owner = info.f_owner
        }

        static func cached(at url: URL) -> Self? {
            var entries: UnsafeMutablePointer<statfs>?
            let count = getmntinfo_r_np(&entries, MNT_NOWAIT)
            guard let entries else { return nil }
            defer { free(entries) }
            guard count > 0 else { return nil }
            func kernelPath(_ path: String) -> String {
                path == "/tmp" || path.hasPrefix("/tmp/") || path == "/var" || path.hasPrefix("/var/")
                    ? "/private" + path : path
            }
            let wanted = kernelPath(url.path)
            return UnsafeBufferPointer(start: entries, count: Int(count)).lazy.compactMap(Self.init).first {
                kernelPath($0.path).utf8.elementsEqual(wanted.utf8)
            }
        }
    }
    private static let nfsIdentityLock = NSLock()
    private static var nfsIdentities: [NFSMount: String] = [:]
    private static var nfsServerPorts: [NFSMount: UInt16] = [:]

    /// Display metadata for a separately mounted rclone loopback export.
    static func nativeLoopbackNFSServerPort(at url: URL) -> UInt16? {
        guard let mount = NFSMount.cached(at: url), mount.owner == geteuid(),
              ["127.0.0.1:/", "localhost:/"].contains(mount.source) else { return nil }
        nfsIdentityLock.lock()
        let cached = nfsServerPorts[mount]
        nfsIdentityLock.unlock()
        if let cached { return cached }
        guard !Thread.isMainThread, let data = nfsMountInformation(at: mount.path, timeout: 2),
              let table = (try? JSONSerialization.jsonObject(with: data)) as? [String: [String: Any]],
              let row = table[mount.source], let path = row["Mount Point"] as? String,
              path.utf8.elementsEqual(mount.path.utf8),
              let settings = row["Current mount parameters"] as? [String: Any],
              let locations = settings["File system locations"] as? [[String: Any]], locations.count == 1,
              locations[0]["Export"] as? String == "/", locations[0]["Locations"] as? [String] == ["127.0.0.1"],
              let options = settings["NFS parameters"] as? [String], options.contains("vers=3"), options.contains("tcp"),
              let rawPort = options.first(where: { $0.hasPrefix("port=") }),
              let port = UInt16(rawPort.dropFirst(5)), port > 0, NFSMount.cached(at: url) == mount else { return nil }
        nfsIdentityLock.lock()
        if nfsServerPorts.count >= 64 { nfsServerPorts.removeAll(keepingCapacity: true) }
        nfsServerPorts[mount] = port
        nfsIdentityLock.unlock()
        return port
    }

    /// Read the kernel's negotiated NFS parameters through Apple's signed
    /// nfsstat. This neither contacts the server nor creates an export marker.
    /// Only a single local TCP endpoint with a random-format root handle can
    /// identify a reconnect. Unknown mount formats remain session-bound.
    static func nativeLoopbackNFSExport(at url: URL) -> String? {
        guard let mount = NFSMount(url),
              ["localhost:/", "127.0.0.1:/", "[::1]:/"].contains(where: { mount.source.hasPrefix($0) }) else { return nil }
        nfsIdentityLock.lock()
        let cached = nfsIdentities[mount]
        nfsIdentityLock.unlock()
        if let cached { return cached }
        guard let data = nfsMountInformation(at: mount.path),
              let table = (try? JSONSerialization.jsonObject(with: data)) as? [String: [String: Any]],
              let record = table[mount.source], record["Mount Point"] as? String == mount.path,
              let settings = record["Current mount parameters"] as? [String: Any],
              let locations = settings["File system locations"] as? [[String: Any]], locations.count == 1,
              let export = locations[0]["Export"] as? String,
              let addresses = locations[0]["Locations"] as? [String], addresses.count == 1,
              ["127.0.0.1", "::1"].contains(addresses[0]),
              let options = settings["NFS parameters"] as? [String],
              options.contains("vers=3"), options.contains("locallocks"),
              options.contains("tcp") || options.contains("tcp6"),
              let portOption = options.first(where: { $0.hasPrefix("port=") }),
              let port = UInt16(portOption.dropFirst(5)), port != 0,
              let fileHandle = settings["filehandle"] as? [String: Any], fileHandle["Length"] as? Int == 16,
              let handle = (fileHandle["Handle"] as? String)?.lowercased(), handle.utf8.count == 32,
              handle.range(of: "^[0-9a-f]{12}4[0-9a-f]{3}[89ab][0-9a-f]{15}$", options: .regularExpression) != nil,
              NFSMount(url) == mount else { return nil }
        let binding = [addresses[0], String(port), export, handle].joined(separator: "\0")
        let identity = "nfs-export:" + Data(SHA256.hash(data: Data(binding.utf8))).base64EncodedString()
        nfsIdentityLock.lock()
        if nfsIdentities.count >= 64 { nfsIdentities.removeAll(keepingCapacity: true) }
        nfsIdentities[mount] = identity
        nfsIdentityLock.unlock()
        return identity
    }

    private static func nfsMountInformation(at mountPath: String, timeout timeoutSeconds: TimeInterval = 45) -> Data? {
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/nfsstat")
        task.arguments = ["-m", "-v", "-f", "JSON", "--", mountPath]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return nil }
        let timeout = DispatchWorkItem {
            if task.isRunning { task.terminate() }
        }
        // A busy filesystem can delay this local kernel query well past a
        // normal process launch. Give it time to establish the export binding
        // before treating the mount as identifiable only for this session.
        DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSeconds, execute: timeout)
        defer { timeout.cancel() }
        let output = pipe.fileHandleForReading
        var data = Data()
        do {
            while let chunk = try output.read(upToCount: 16 * 1024), !chunk.isEmpty {
                data.append(chunk)
                if data.count > 512 * 1024 {
                    task.terminate()
                    task.waitUntilExit()
                    return nil
                }
            }
        } catch {
            if task.isRunning { task.terminate() }
            task.waitUntilExit()
            return nil
        }
        task.waitUntilExit()
        return task.terminationStatus == 0 ? data : nil
    }

    static func nativeToken(at url: URL) -> String? {
        var filesystem = statfs()
        guard statfs(url.path, &filesystem) == 0 else { return nil }
        func string<T>(_ value: inout T) -> String {
            withUnsafePointer(to: &value) { $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<T>.size) { String(cString: $0) } }
        }
        let type = string(&filesystem.f_fstypename).lowercased()
        let format = (try? url.resourceValues(forKeys: [.volumeLocalizedFormatDescriptionKey]).volumeLocalizedFormatDescription)?.lowercased() ?? ""
        guard ["openntfs", "openntfs2", "ntfs"].contains(type) || format.contains("openntfs") else { return nil }
        var device = string(&filesystem.f_mntfromname)
        if device.range(of: #"^/dev/(?:r)?disk[0-9]+(?:s[0-9]+)*$"#, options: .regularExpression) != nil,
           let boot = bootToken(device: device) { return boot }
        let mount = URL(fileURLWithPath: string(&filesystem.f_mntonname), isDirectory: true)
        // FSKit may hold the raw device exclusively. NTFS exposes the same boot
        // sector through its reserved, regular $Boot metadata stream.
        if let boot = readBoot(path: mount.appendingPathComponent("$Boot").path, regular: true) { return boot }
        if let session = DASessionCreate(kCFAllocatorDefault),
           let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, mount as CFURL),
           let description = DADiskCopyDescription(disk) as NSDictionary?,
           let name = DADiskGetBSDName(disk) {
            device = "/dev/" + String(cString: name)
            if device.range(of: #"^/dev/disk[0-9]+(?:s[0-9]+)*$"#, options: .regularExpression) != nil,
                let boot = bootToken(device: device) { return boot }
            guard let value = description.object(forKey: kDADiskDescriptionMediaUUIDKey) else { return nil }
            let reference = value as CFTypeRef
            if CFGetTypeID(reference) == CFUUIDGetTypeID() {
                let uuid = unsafeBitCast(reference, to: CFUUID.self)
                if let text = CFUUIDCreateString(kCFAllocatorDefault, uuid) {
                    return "partition:" + (text as String)
                }
            }
        }
        return nil
    }
    private static func bootToken(device: String) -> String? {
        readBoot(path: device, regular: false)
    }
    private static func readBoot(path: String, regular: Bool) -> String? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0,
            (regular ? info.st_mode & S_IFMT == S_IFREG && info.st_size >= 512 : [S_IFBLK, S_IFCHR].contains(info.st_mode & S_IFMT)) else { return nil }
        var data = Data(count: 512)
        let count = data.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, $0.count, 0) }
        guard count == 512 else { return nil }
        return ntfsBootToken(data)
    }
#endif
    static func ntfsBootToken(_ data: Data) -> String? {
        let bytes = Array(data)
        guard bytes.count == 512, Array(bytes[3..<11]) == Array("NTFS    ".utf8), bytes[510] == 0x55, bytes[511] == 0xaa else { return nil }
        func little(_ offset: Int, _ count: Int) -> UInt64 {
            (0..<count).reduce(0) { $0 | UInt64(bytes[offset + $1]) << ($1 * 8) }
        }
        let sector = little(11, 2), cluster = UInt64(bytes[13]), sectors = little(40, 8), serial = little(72, 8)
        guard [512, 1024, 2048, 4096].contains(sector), cluster > 0, cluster <= 128,
            cluster & (cluster - 1) == 0, sectors >= 1024, sectors <= UInt64(Int64.max) / sector, serial != 0 else { return nil }
        return "ntfs:" + String(format: "%016llX", serial) + ":\(sector):\(sectors)"
    }
}

/// The selected directory entry, including symlinks themselves.
struct SelectedFileIdentity: Codable, Equatable, Sendable {
    private let device: dev_t
    private let inode: ino_t
    private let birthSeconds: Int
    private let birthNanoseconds: Int
    private var ntfsVolume: String?

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        birthSeconds = info.st_birthtimespec.tv_sec
        birthNanoseconds = info.st_birthtimespec.tv_nsec
    }

    init(at url: URL) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        self.init(info)
    }

    func bindingNTFSVolume(at url: URL) -> Self {
        guard ntfsVolume == nil, matches(url),
              let token = try? VolumeIdentity.token(at: url.deletingLastPathComponent()), token.hasPrefix("ntfs:"),
              matches(url) else { return self }
        var bound = self
        bound.ntfsVolume = token
        return bound
    }

    func describesSameEntry(as other: Self) -> Bool {
        inode == other.inode && birthSeconds == other.birthSeconds &&
            birthNanoseconds == other.birthNanoseconds &&
            ntfsVolume == other.ntfsVolume && (ntfsVolume != nil || device == other.device)
    }

    func verify(at url: URL) throws {
        guard matches(url) else { throw Mismatch() }
    }

    struct Mismatch: Error {}

    func matches(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && matches(info, at: url)
    }

    func matches(_ info: stat, at url: URL) -> Bool {
        guard inode == info.st_ino, birthSeconds == info.st_birthtimespec.tv_sec,
              birthNanoseconds == info.st_birthtimespec.tv_nsec else { return false }
        if let ntfsVolume {
            return (try? VolumeIdentity.matches(ntfsVolume, at: url.deletingLastPathComponent())) == true
        }
        return device == info.st_dev
    }
}
