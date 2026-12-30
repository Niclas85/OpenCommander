import Foundation
import Security
import Darwin
import IOKit
import CryptoKit

/// Shared by the unprivileged app and the narrowly scoped root service.
enum NTFSAccessPolicy {
    static let service = "com.github.niklaus85.OpenCommander.NTFSAccess"
    static let host = "com.github.niklaus85.OpenCommander"
    static let deviceAccessDeniedReply = "DEVICE_ACCESS_DENIED\n"
    private static let deviceAccessDeniedCode = 2
    static let staleHelper = NSError(domain: service, code: 3)

    static func helperIsFromDifferentBundle(pid: pid_t, expected: URL) -> Bool {
        guard pid > 0 else { return false }
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let capacity = UInt32(path.count)
        guard proc_pidpath(pid, &path, capacity) > 0 else { return false }
        let running = URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath()
        // The IPC code-signing requirement establishes trust. This check only
        // distinguishes a known older bundle from a genuine access denial.
        return running.lastPathComponent == expected.lastPathComponent &&
            running.path != expected.resolvingSymlinksInPath().path
    }

    static func registeredHelperIsStale(expected: URL, signingRequirement: String) -> Bool {
        let connection = NSXPCConnection(machServiceName: service, options: .privileged)
        connection.setCodeSigningRequirement(signingRequirement)
        connection.remoteObjectInterface = NSXPCInterface(with: NTFSAccessProtocol.self)
        connection.resume()
        defer { connection.invalidate() }
        let finished = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var authenticatedReply = false
        let proxy = connection.remoteObjectProxyWithErrorHandler { _ in finished.signal() } as? NTFSAccessProtocol
        guard let proxy else { return false }
        // Every issued lease token is a nonempty UUID. This intentionally
        // invalid token reaches older helpers without closing any lease or
        // opening a device. Only a reply from the verified peer tells us its PID.
        proxy.end(token: "") { error in
            lock.lock()
            authenticatedReply = error != nil
            lock.unlock()
            finished.signal()
        }
        guard finished.wait(timeout: .now() + 2) == .success else { return false }
        lock.lock()
        let replied = authenticatedReply
        lock.unlock()
        return replied && helperIsFromDifferentBundle(pid: connection.processIdentifier, expected: expected)
    }
    static func extensionExplicitlyDisabled(matchingStates: [Bool], discoveryFailed: Bool) -> Bool {
        !discoveryFailed && !matchingStates.isEmpty && !matchingStates.contains(true)
    }
    static func isMounted(_ info: [String: Any]) -> Bool {
        guard let path = info["MountPoint"] as? String else { return false }
        return !path.isEmpty
    }
    static func executableURL() throws -> URL {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var path = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&path, &size) == 0 else { throw failure("Executable path unavailable") }
        return URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath()
    }
    static func validDevice(_ value: String) -> Bool {
        value.range(of: #"\Adisk[0-9]+s[0-9]+\z"#, options: .regularExpression) != nil && value.count < 40
    }
    struct MediaAttachment {
        let uuid: String
        let entryID: UInt64?

        func matches(_ other: MediaAttachment) -> Bool {
            guard uuid == other.uuid else { return false }
            if let entryID, let otherID = other.entryID { return entryID == otherID }
            // IOKit may briefly omit an entry. Until it is visible, keep the
            // retry guard for this BSD device and partition UUID.
            return true
        }

        func stillAttached(as currentEntryID: UInt64?) -> Bool {
            entryID == nil || entryID == currentEntryID
        }
    }
    static func mediaEntryID(device: String) -> UInt64? {
        guard let matching = IOBSDNameMatching(kIOMainPortDefault, 0, device) else { return nil }
        let media = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard media != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(media) }
        var entryID: UInt64 = 0
        return IORegistryEntryGetRegistryEntryID(media, &entryID) == KERN_SUCCESS && entryID != 0 ? entryID : nil
    }
    // MBR partitions have no GPT DiskUUID. Derive a lease identifier valid
    // only for this boot and this particular IOMedia attachment. Both XPC
    // peers recompute it independently, including after unmount.
    static func mountIdentity(_ info: [String: Any], device: String) -> String? {
        if info["Content"] as? String == "Microsoft Basic Data" {
            return info["DiskUUID"] as? String
        }
        guard validDevice(device), info["DeviceIdentifier"] as? String == device,
              info["Content"] as? String == "Windows_NTFS", info["DiskUUID"] == nil,
              let offset = info["PartitionMapPartitionOffset"] as? UInt64, offset > 0,
              let size = info["IOKitSize"] as? UInt64,
              let entry = mediaEntryID(device: device) else { return nil }
        var boot = [CChar](repeating: 0, count: 64)
        var length = boot.count
        guard sysctlbyname("kern.bootsessionuuid", &boot, &length, nil, 0) == 0,
              length > 1, length <= boot.count, boot[length - 1] == 0,
              let session = UUID(uuidString: String(cString: boot)) else { return nil }
        return attachmentIdentity(session: session, entry: entry, offset: offset, size: size)
    }

    static func attachmentIdentity(session: UUID, entry: UInt64, offset: UInt64, size: UInt64) -> String {
        let key = "OpenCommander-MBR-\(session.uuidString)-\(entry)-\(offset)-\(size)"
        let hash = SHA256.hash(data: Data(key.utf8))
        return hash.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)).uuidString }
    }

    static func eligible(_ info: [String: Any], device: String, uuid: String) -> Bool {
        guard validDevice(device), UUID(uuidString: uuid) != nil,
              info["DeviceIdentifier"] as? String == device,
              mountIdentity(info, device: device) == uuid,
              info["Internal"] as? Bool == false,
              info["WholeDisk"] as? Bool == false,
              info["WritableMedia"] as? Bool == true,
              info["BusProtocol"] as? String == "USB",
              let size = info["IOKitSize"] as? UInt64, size >= 1024 * 1024 else { return false }
        return true
    }
    static func automaticMountSource(_ info: [String: Any], device: String, uuid: String) -> String? {
        guard eligible(info, device: device, uuid: uuid),
              info["FilesystemType"] as? String == "ntfs", info["WritableVolume"] as? Bool == false,
              let path = info["MountPoint"] as? String, path.hasPrefix("/Volumes/"),
              path.count > "/Volumes/".count else { return nil }
        return path
    }
    static func restoreReadOnlyMount(device: String, attachment: MediaAttachment,
                                     currentEntryID: () -> UInt64?, readInfo: () throws -> [String: Any],
                                     mountReadOnly: () throws -> Void) -> Bool {
        let uuid = attachment.uuid
        guard let current = try? readInfo(), eligible(current, device: device, uuid: uuid),
              attachment.stillAttached(as: currentEntryID()) else { return false }
        if isMounted(current) {
            return automaticMountSource(current, device: device, uuid: uuid) != nil
        }
        // Disk Arbitration can complete even when the command's reply fails.
        // Report the observed volume state, independent of the command status.
        try? mountReadOnly()
        guard let recovered = try? readInfo(), attachment.stillAttached(as: currentEntryID()) else { return false }
        return automaticMountSource(recovered, device: device, uuid: uuid) != nil
    }
    struct MountedFileSystem: Equatable {
        let path: String
        let source: String
        let type: String
        let readOnly: Bool
    }
    static func mountedFileSystem(at path: String) -> MountedFileSystem? {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return nil }
        func string<T>(_ bytes: T) -> String {
            withUnsafeBytes(of: bytes) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        return MountedFileSystem(path: string(info.f_mntonname), source: string(info.f_mntfromname),
                                 type: string(info.f_fstypename), readOnly: info.f_flags & UInt32(MNT_RDONLY) != 0)
    }
    static func writableMountConfirmed(_ info: [String: Any], device: String, uuid: String,
                                       expectedPath: String, mounted: MountedFileSystem?) -> Bool {
        guard eligible(info, device: device, uuid: uuid), info["WritableVolume"] as? Bool == true,
              info["MountPoint"] as? String == expectedPath, let mounted else { return false }
        // Disk Arbitration names both drivers "ntfs". The VFS mount records
        // the driver and the real filesystem boundary selected by mount(8).
        return mounted.path == expectedPath && mounted.source == "/dev/" + device &&
            ["openntfs", "openntfs2"].contains(mounted.type) && !mounted.readOnly
    }
    static func failure(_ reason: String) -> NSError {
        NSError(domain: service, code: 1, userInfo: [NSLocalizedDescriptionKey: reason])
    }
    static func deviceIOFailure(_ errorCode: Int32, fallback: String) -> NSError {
        guard errorCode == EPERM || errorCode == EACCES else { return failure(fallback) }
        return NSError(domain: service, code: deviceAccessDeniedCode,
                       userInfo: [NSLocalizedDescriptionKey: "macOS denied raw NTFS device access"])
    }
    static func isDeviceAccessDenied(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == service && error.code == deviceAccessDeniedCode
    }
    static func leaseFailure(reply: String?) -> NSError {
        if reply == deviceAccessDeniedReply {
            return deviceIOFailure(EPERM, fallback: "External NTFS access refused")
        }
        return failure("External NTFS access refused")
    }
    struct CommandExit: LocalizedError {
        let status: Int32
        let exitedNormally: Bool
        var extensionDisabled = false
        var writeRefused = false

        var errorDescription: String? { "NTFS operation refused (\(status))" }
        var isUnavailable: Bool { exitedNormally && status == EX_UNAVAILABLE }
    }
    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 15, fsKitModule: String? = nil) throws -> Data {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path); process.arguments = args
        process.standardOutput = pipe
        process.standardError = fsKitModule == nil ? FileHandle.nullDevice : pipe
        let readHandle = pipe.fileHandleForReading
        let descriptor = readHandle.fileDescriptor
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw failure("NTFS command output is unavailable")
        }
        let outputQueue = DispatchQueue(label: "OpenCommander.NTFSCommandOutput")
        let reader = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: outputQueue)
        let maximumOutput = 1024 * 1024
        var output = Data()
        func drainOutput() {
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            for _ in 0..<16 {
                let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return }
                output.append(contentsOf: buffer.prefix(min(count, maximumOutput - output.count)))
            }
        }
        reader.setEventHandler { drainOutput() }
        reader.resume()
        defer {
            reader.cancel()
            outputQueue.sync {}
            try? readHandle.close()
        }
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if done.wait(timeout: .now() + 1) == .timedOut { kill(process.processIdentifier, SIGKILL); process.waitUntilExit() }
            throw failure("NTFS operation timed out")
        }
        // A subprocess may keep the pipe open after the command exits.
        // Drain available bytes in order without waiting for that process.
        let result = outputQueue.sync {
            drainOutput()
            return output
        }
        guard process.terminationStatus == 0, process.terminationReason == .exit else {
            var failure = CommandExit(status: process.terminationStatus, exitedNormally: process.terminationReason == .exit)
            if failure.exitedNormally, fsKitModule != nil {
                let message = String(decoding: result, as: UTF8.self)
                failure.writeRefused = message.contains("Write refused:") ||
                    message.contains("NSPOSIXErrorDomain error 30.") ||
                    message.contains("NSPOSIXErrorDomain Code=30 ")
            }
            if failure.isUnavailable, let fsKitModule {
                let disabled = "Module \(fsKitModule) is disabled!"
                failure.extensionDisabled = String(decoding: result, as: UTF8.self).split(whereSeparator: \.isNewline).contains { $0 == disabled }
            }
            throw failure
        }
        return result
    }
    static func info(_ device: String) throws -> [String: Any] {
        guard validDevice(device) else { throw failure("Invalid partition") }
        let data = try run("/usr/sbin/diskutil", ["info", "-plist", "/dev/" + device])
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { throw failure("Invalid disk information") }
        return info
    }
    static func signingRequirement(identifier: String) throws -> String {
        var code: SecCode?, staticCode: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
              team.range(of: #"^[A-Z0-9]{10}$"#, options: .regularExpression) != nil else { throw failure("Missing signed team identity") }
        return "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
    }
}

@objc protocol NTFSAccessProtocol {
    func begin(device: String, uuid: String, reply: @escaping (String?, NSError?) -> Void)
    func end(token: String, reply: @escaping (NSError?) -> Void)
}
