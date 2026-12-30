import Foundation

let uuid = "005C1A70-98E8-48E6-8809-334901DC6E32"
let disk = "disk4s1"
precondition(!NTFSAccessPolicy.isMounted([:]))
precondition(!NTFSAccessPolicy.isMounted(["MountPoint": ""]))
precondition(NTFSAccessPolicy.isMounted(["MountPoint": "/Volumes/Elements"]))
let executable = try NTFSAccessPolicy.executableURL()
precondition(FileManager.default.isExecutableFile(atPath: executable.path))
let installation = executable.deletingLastPathComponent().appendingPathComponent("Current.app/Contents/MacOS")
let expectedHelper = installation.appendingPathComponent(executable.lastPathComponent)
precondition(NTFSAccessPolicy.helperIsFromDifferentBundle(pid: getpid(), expected: expectedHelper))
precondition(!NTFSAccessPolicy.helperIsFromDifferentBundle(pid: getpid(), expected: executable))
precondition(!NTFSAccessPolicy.helperIsFromDifferentBundle(pid: getpid(), expected: installation.appendingPathComponent("DifferentExecutable")))
precondition(!NTFSAccessPolicy.helperIsFromDifferentBundle(pid: 0, expected: expectedHelper))
precondition(!NTFSAccessPolicy.isDeviceAccessDenied(NTFSAccessPolicy.staleHelper))
print("PASS stale NTFS helper classification requires an observed executable in another bundle")
let valid: [String: Any] = ["DeviceIdentifier": disk, "DiskUUID": uuid,
    "Internal": false, "WholeDisk": false, "WritableMedia": true,
    "BusProtocol": "USB", "Content": "Microsoft Basic Data", "IOKitSize": UInt64(5_000_945_205_248)]
precondition(NTFSAccessPolicy.eligible(valid, device: disk, uuid: uuid))
var mounted = valid
mounted["FilesystemType"] = "ntfs"
mounted["WritableVolume"] = false
mounted["MountPoint"] = "/Volumes/Elements"
precondition(NTFSAccessPolicy.automaticMountSource(mounted, device: disk, uuid: uuid) == "/Volumes/Elements")
for (key, value) in [("DeviceIdentifier", "disk4s2" as Any), ("DiskUUID", UUID().uuidString),
                     ("WritableVolume", true), ("MountPoint", "/Volumes/"), ("MountPoint", "/private/tmp/Elements"),
                     ("FilesystemType", "exfat")] {
    var changed = mounted; changed[key] = value
    precondition(NTFSAccessPolicy.automaticMountSource(changed, device: disk, uuid: uuid) == nil)
}
print("PASS automount requires the same external USB NTFS partition with a read-only mount path")
func recover(_ replies: [[String: Any]], commandFails: Bool = false,
             expectedEntry: UInt64? = 321, observedEntries: [UInt64?] = [321, 321]) -> (Bool, Int) {
    var states = replies
    var entries = observedEntries.makeIterator()
    var calls = 0
    let attachment = NTFSAccessPolicy.MediaAttachment(uuid: uuid, entryID: expectedEntry)
    let restored = NTFSAccessPolicy.restoreReadOnlyMount(device: disk, attachment: attachment, currentEntryID: {
        entries.next() ?? nil
    }, readInfo: {
        guard !states.isEmpty else { throw NTFSAccessPolicy.failure("Device unavailable") }
        return states.removeFirst()
    }, mountReadOnly: {
        calls += 1
        if commandFails { throw NTFSAccessPolicy.failure("Mount reply lost") }
    })
    return (restored, calls)
}
var writable = mounted
writable["WritableVolume"] = true
var different = valid
different["DiskUUID"] = UUID().uuidString
precondition(recover([mounted]) == (true, 0))
precondition(recover([writable]) == (false, 0))
precondition(recover([different]) == (false, 0))
precondition(recover([valid, mounted]) == (true, 1))
precondition(recover([valid, mounted], commandFails: true) == (true, 1))
precondition(recover([valid, valid], commandFails: true) == (false, 1))
precondition(recover([valid, different]) == (false, 1))
precondition(recover([valid]) == (false, 1))
precondition(recover([mounted], observedEntries: [322]) == (false, 0))
precondition(recover([valid, mounted], observedEntries: [322, 322]) == (false, 0))
precondition(recover([valid, mounted], observedEntries: [321, 322]) == (false, 1))
precondition(recover([valid, mounted], observedEntries: [nil, nil]) == (false, 0))
precondition(recover([valid, mounted], expectedEntry: nil, observedEntries: [nil, nil]) == (true, 1))
print("PASS failed NTFS mount only reports read-only availability for the confirmed original volume")
let expectedPath = "/Volumes/OpenCommander-" + uuid
writable["MountPoint"] = expectedPath
let actualMount = NTFSAccessPolicy.MountedFileSystem(path: expectedPath, source: "/dev/" + disk,
                                                    type: "openntfs", readOnly: false)
func confirms(_ info: [String: Any], _ mount: NTFSAccessPolicy.MountedFileSystem?) -> Bool {
    NTFSAccessPolicy.writableMountConfirmed(info, device: disk, uuid: uuid,
                                            expectedPath: expectedPath, mounted: mount)
}
precondition(confirms(writable, actualMount))
precondition(confirms(writable, .init(path: expectedPath, source: "/dev/" + disk, type: "openntfs2", readOnly: false)))
precondition(!confirms(writable, nil))
precondition(!confirms(mounted, actualMount))
for (key, value) in [("DiskUUID", UUID().uuidString), ("MountPoint", "/Volumes/Other"),
                     ("DeviceIdentifier", "disk4s2")] {
    var changed = writable
    changed[key] = value
    precondition(!confirms(changed, actualMount))
}
for mount in [
    NTFSAccessPolicy.MountedFileSystem(path: "/Volumes", source: "/dev/" + disk, type: "openntfs", readOnly: false),
    .init(path: expectedPath, source: "/dev/disk4s2", type: "openntfs", readOnly: false),
    .init(path: expectedPath, source: "/dev/" + disk, type: "ntfs", readOnly: false),
    .init(path: expectedPath, source: "/dev/" + disk, type: "openntfs", readOnly: true)
] {
    precondition(!confirms(writable, mount))
}
print("PASS writable NTFS requires matching Disk Arbitration identity and exact read-write OpenCommander VFS mount")
let firstAttachment = NTFSAccessPolicy.MediaAttachment(uuid: uuid, entryID: 321)
precondition(firstAttachment.matches(.init(uuid: uuid, entryID: 321)))
precondition(!firstAttachment.matches(.init(uuid: uuid, entryID: 322)))
precondition(!firstAttachment.matches(.init(uuid: UUID().uuidString, entryID: 321)))
precondition(firstAttachment.matches(.init(uuid: uuid, entryID: nil)))
precondition(NTFSAccessPolicy.MediaAttachment(uuid: uuid, entryID: nil).matches(firstAttachment))
print("PASS NTFS retry distinguishes reattached IOMedia and keeps the guard through transient discovery gaps")
for device in ["disk4", "/dev/disk4s1", "../disk4s1", "disk4s1;id", "disk4s1\n", "disk4s1s1", "", "disk-1s1"] {
    precondition(!NTFSAccessPolicy.validDevice(device))
    precondition(!NTFSAccessPolicy.eligible(valid, device: device, uuid: uuid))
}
precondition(!NTFSAccessPolicy.eligible(valid, device: disk, uuid: UUID().uuidString))
for (key, value) in [("Internal", true as Any), ("WholeDisk", true), ("WritableMedia", false),
                     ("BusProtocol", "Disk Image"), ("Content", "Apple_APFS"), ("IOKitSize", UInt64(512))] {
    var changed = valid; changed[key] = value
    precondition(!NTFSAccessPolicy.eligible(changed, device: disk, uuid: uuid))
}
for key in valid.keys {
    var missing = valid; missing.removeValue(forKey: key)
    precondition(!NTFSAccessPolicy.eligible(missing, device: disk, uuid: uuid))
}
let output = try NTFSAccessPolicy.run("/usr/bin/printf", ["test-output"])
precondition(String(data: output, encoding: .utf8) == "test-output")
let largeOutput = try NTFSAccessPolicy.run("/usr/bin/awk",
    ["BEGIN { for (i = 0; i < 40000; i++) printf \"%08d\\n\", i }"])
let expectedOutput = (0..<40000).map { String(format: "%08d\n", $0) }.joined()
precondition(largeOutput == Data(expectedOutput.utf8), "NTFS command output arrived out of order")
let pipeStart = ProcessInfo.processInfo.systemUptime
let inheritedPipe = try NTFSAccessPolicy.run("/bin/sh",
    ["-c", "/bin/sleep 3 & printf '%s' 'completed'"], timeout: 0.5)
precondition(inheritedPipe == Data("completed".utf8))
precondition(ProcessInfo.processInfo.systemUptime - pipeStart < 1.5, "An inherited pipe delayed NTFS command completion")
print("PASS NTFS output stays ordered and returns when the command exits, even if its child retains the pipe")
do {
    _ = try NTFSAccessPolicy.run("/usr/bin/false", [])
    fatalError("Nonzero status accepted")
} catch let error as NTFSAccessPolicy.CommandExit {
    precondition(error.status == 1 && !error.isUnavailable)
}
do {
    _ = try NTFSAccessPolicy.run("/bin/sh", ["-c", "exit 69"])
    fatalError("Unavailable exit status accepted")
} catch let error as NTFSAccessPolicy.CommandExit {
    precondition(error.status == 69 && error.isUnavailable)
}
precondition(!NTFSAccessPolicy.CommandExit(status: 69, exitedNormally: false).isUnavailable)
print("PASS normal exit 69 identifies unavailable FSKit invocation; generic failures and signals stay distinct")
let moduleIdentifier = "com.github.niklaus85.OpenCommander.NTFSModuleV2"
for (status, diagnostic, expectedDisabled) in [
    (69, "Module \(moduleIdentifier) is disabled!", true),
    (69, "Module other.fs.Module is disabled!", false),
    (69, "mount: Unable to invoke task", false),
    (1, "Module \(moduleIdentifier) is disabled!", false),
] {
    do {
        _ = try NTFSAccessPolicy.run("/bin/sh", ["-c", "printf '%s\\n' \"$1\" >&2; exit \"$2\"", "fskit-fixture", diagnostic, String(status)],
                                     fsKitModule: moduleIdentifier)
        fatalError("Nonzero FSKit status accepted")
    } catch let error as NTFSAccessPolicy.CommandExit {
        precondition(error.extensionDisabled == expectedDisabled)
        precondition(!error.localizedDescription.contains(diagnostic))
    }
}
print("PASS FSKit identifies the exact disabled module without forwarding stderr")
precondition(NTFSAccessPolicy.extensionExplicitlyDisabled(matchingStates: [false], discoveryFailed: false))
precondition(!NTFSAccessPolicy.extensionExplicitlyDisabled(matchingStates: [], discoveryFailed: false))
precondition(!NTFSAccessPolicy.extensionExplicitlyDisabled(matchingStates: [false, true], discoveryFailed: false))
precondition(!NTFSAccessPolicy.extensionExplicitlyDisabled(matchingStates: [false], discoveryFailed: true))
print("PASS only an explicitly disabled FSKit module blocks a writable remount")
do { _ = try NTFSAccessPolicy.run("/bin/sleep", ["2"], timeout: 0.05); fatalError("Timeout accepted") } catch {}
for code in [EPERM, EACCES] {
    precondition(NTFSAccessPolicy.isDeviceAccessDenied(NTFSAccessPolicy.deviceIOFailure(code, fallback: "Read failed")))
}
for code in [EIO, ENOENT, EBUSY] {
    let error = NTFSAccessPolicy.deviceIOFailure(code, fallback: "Read failed")
    precondition(!NTFSAccessPolicy.isDeviceAccessDenied(error) && error.localizedDescription == "Read failed")
}
precondition(NTFSAccessPolicy.isDeviceAccessDenied(NTFSAccessPolicy.leaseFailure(reply: NTFSAccessPolicy.deviceAccessDeniedReply)))
for response in [nil, "", "READY\n", "DEVICE_ACCESS_DENIED", "DEVICE_ACCESS_DENIED\ntrailing data"] {
    precondition(!NTFSAccessPolicy.isDeviceAccessDenied(NTFSAccessPolicy.leaseFailure(reply: response)))
}
print("PASS NTFS access policy: external USB partition only; internal/whole/image/non-NTFS/readonly/missing/mismatched identities refused")
print("PASS NTFS command boundary: exact output, nonzero exit and bounded timeout")
print("PASS NTFS access denial status survives the helper reply; I/O faults and malformed replies stay generic")

let helperQueue = DispatchQueue(label: "OpenCommander.NTFSAccessConnectionLifetimeTest")
let idle = DispatchSemaphore(value: 0)
let lifetime = NTFSAccessConnectionLifetime(queue: helperQueue, idleDelay: .milliseconds(80)) { idle.signal() }
let firstConnection = UUID(), lastConnection = UUID()
helperQueue.sync {
    lifetime.scheduleIdleExit()
    lifetime.connected(firstConnection)
    lifetime.connected(lastConnection)
    lifetime.disconnected(firstConnection)
}
precondition(idle.wait(timeout: .now() + .milliseconds(160)) == .timedOut)
helperQueue.sync {
    lifetime.disconnected(lastConnection)
    lifetime.disconnected(lastConnection)
    // A connection accepted during the idle grace period cancels shutdown.
    lifetime.connected(firstConnection)
}
precondition(idle.wait(timeout: .now() + .milliseconds(160)) == .timedOut)
helperQueue.sync { lifetime.disconnected(firstConnection) }
precondition(idle.wait(timeout: .now() + .seconds(3)) == .success)
precondition(idle.wait(timeout: .now() + .milliseconds(160)) == .timedOut)
print("PASS NTFS helper exits only after its last connection closes and no new connection arrives")

let bootID = UUID()
let mbrKey = NTFSAccessPolicy.attachmentIdentity(session: bootID, entry: 123, offset: 512, size: 12345678)
precondition(UUID(uuidString: mbrKey) != nil)
precondition(mbrKey != NTFSAccessPolicy.attachmentIdentity(session: bootID, entry: 124, offset: 512, size: 12345678))
precondition(mbrKey != NTFSAccessPolicy.attachmentIdentity(session: UUID(), entry: 123, offset: 512, size: 12345678))
var mbr = mounted
mbr["Content"] = "Windows_NTFS"
precondition(!NTFSAccessPolicy.eligible(mbr, device: disk, uuid: uuid))
mbr.removeValue(forKey: "DiskUUID")
precondition(NTFSAccessPolicy.mountIdentity(mbr, device: disk) == nil)
print("PASS MBR lease requires an attachment and rejects stale or ambiguous identities")
for (message, refused) in [
    ("mount: Write refused: NTFS is marked dirty", true),
    ("NSPOSIXErrorDomain Code=30 UserInfo={...}", true),
    ("NSPOSIXErrorDomain Code=300 other", false),
    ("mount: Unable to invoke task", false)
] {
    do {
        _ = try NTFSAccessPolicy.run("/bin/sh", ["-c", "echo \"$1\" >&2; exit 69", "test", message],
                                     fsKitModule: "test")
        fatalError("Unsuccessful mount accepted")
    } catch let error as NTFSAccessPolicy.CommandExit {
        precondition(error.writeRefused == refused && !error.extensionDisabled)
        precondition(!error.localizedDescription.contains(message))
    }
}
print("PASS FSKit distinguishes write refusal from unavailable extension without exposing diagnostics")
