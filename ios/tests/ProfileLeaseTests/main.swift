import Foundation
import Darwin

let fm = FileManager.default
if CommandLine.arguments.count == 5, CommandLine.arguments[1] == "receive" {
    let profile = URL(fileURLWithPath: CommandLine.arguments[2])
    guard profile.deletingLastPathComponent().lastPathComponent.hasPrefix("OpenCommander-ProfileLease-") else { exit(2) }
    let lease = try CommanderProfileLease(directory: profile)
    let expected = CommandLine.arguments[4]
    lease.receiveFolders { path in
        guard path == expected else { return false }
        do {
            try Data(path.utf8).write(to: profile.appendingPathComponent("Received.txt"), options: .withoutOverwriting)
            return true
        } catch { return false }
    }
    try Data("ready".utf8).write(to: URL(fileURLWithPath: CommandLine.arguments[3]), options: .withoutOverwriting)
    withExtendedLifetime(lease) { RunLoop.current.run(until: Date().addingTimeInterval(15)) }
    exit(0)
}
if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "hold" {
    let profile = URL(fileURLWithPath: CommandLine.arguments[2])
    guard profile.deletingLastPathComponent().lastPathComponent.hasPrefix("OpenCommander-ProfileLease-") else { exit(2) }
    let lease = try CommanderProfileLease(directory: profile)
    try Data("ready".utf8).write(to: URL(fileURLWithPath: CommandLine.arguments[3]), options: .withoutOverwriting)
    withExtendedLifetime(lease) { while true { pause() } }
    exit(0)
}
let root = fm.temporaryDirectory.appendingPathComponent("OpenCommander-ProfileLease-" + UUID().uuidString)
try fm.createDirectory(at: root, withIntermediateDirectories: false)
defer { try? fm.removeItem(at: root) }
func require(_ value: Bool, _ message: String) throws {
    if !value { throw NSError(domain: "ProfileLeaseTest", code: 1, userInfo: [NSLocalizedDescriptionKey:message]) }
}
func refuses(_ folder: URL, _ expected: CommanderProfileLease.Failure) throws {
    do { _ = try CommanderProfileLease(directory: folder); throw NSError(domain:"MissingRefusal",code:1) }
    catch let error as CommanderProfileLease.Failure { try require(error == expected, "wrong refusal") }
}
let profile = root.appendingPathComponent("Profile-A")
var owner: CommanderProfileLease? = try CommanderProfileLease(directory: profile)
try refuses(profile, .inUse)
let alias = root.appendingPathComponent("Alias-A")
try fm.createSymbolicLink(at: alias, withDestinationURL: profile)
try refuses(alias, .inUse)
let independent = try CommanderProfileLease(directory: root.appendingPathComponent("Profile-B"))
withExtendedLifetime(independent) {}
let path = profile.appendingPathComponent(".opencommander-profile.lock").path
let mode = try fm.attributesOfItem(atPath:path)[.posixPermissions] as! NSNumber
try require(mode.intValue == 0o600, "private lease permissions")
withExtendedLifetime(owner) {}
owner = nil
do { let reopened = try CommanderProfileLease(directory: profile); withExtendedLifetime(reopened) {} }
print("PASS profile lease excludes second writer and path alias, independent profile works, private lock, normal release")

for signal in [SIGTERM, SIGKILL] {
    let child = Process(), ready = root.appendingPathComponent("ready-\(signal)")
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = ["hold",profile.path,ready.path]
    try child.run()
    defer { if child.isRunning { child.terminate(); child.waitUntilExit() } }
    let deadline = Date().addingTimeInterval(10)
    while !fm.fileExists(atPath: ready.path), child.isRunning, Date() < deadline { Thread.sleep(forTimeInterval:0.01) }
    try require(fm.fileExists(atPath:ready.path), "child did not acquire lease")
    try refuses(profile, .inUse)
    try require(kill(child.processIdentifier, signal) == 0, "could not signal own child")
    child.waitUntilExit()
    try require(child.terminationReason == .uncaughtSignal && child.terminationStatus == signal, "wrong child exit")
    let recovered = try CommanderProfileLease(directory:profile)
    withExtendedLifetime(recovered) {}
    print("PASS actual child signal\(signal) releases kernel lease; fresh owner acquires without deleting lock")
}
let malicious = root.appendingPathComponent("Symlink-lock")
try fm.createDirectory(at:malicious,withIntermediateDirectories:false)
let sentinel = root.appendingPathComponent("Sentinel.txt")
try Data("do not alter".utf8).write(to:sentinel)
try fm.createSymbolicLink(at:malicious.appendingPathComponent(".opencommander-profile.lock"),withDestinationURL:sentinel)
try refuses(malicious,.unavailable)
let bytes = try Data(contentsOf:sentinel)
try require(bytes == Data("do not alter".utf8), "sentinel changed")
print("PASS symlink lock refuses without altering target")

for kind in ["Hardlink", "Directory", "FIFO"] {
    let folder = root.appendingPathComponent(kind + "-lock")
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    let lock = folder.appendingPathComponent(".opencommander-profile.lock")
    if kind == "Hardlink" { try fm.linkItem(at: sentinel, to: lock) }
    else if kind == "Directory" { try fm.createDirectory(at: lock, withIntermediateDirectories: false) }
    else { try require(mkfifo(lock.path, 0o600) == 0, "could not create own FIFO fixture") }
    try refuses(folder, .unavailable)
    let intact = try Data(contentsOf: sentinel)
    try require(intact == Data("do not alter".utf8), "special lock changed sentinel")
}
print("PASS hardlink, directory and FIFO locks refuse safely without blocking or altering target")

let receiver = Process(), ready = root.appendingPathComponent("receiver-ready")
let handoffPath = root.path + "/Gr\u{00fc}\u{00df}e 日本語 ;$(printf literal) % "
let handoff = URL.nativeFileURL(handoffPath, isDirectory: true)
receiver.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
receiver.arguments = ["receive", profile.path, ready.path, handoff.path]
try receiver.run()
defer { if receiver.isRunning { receiver.terminate(); receiver.waitUntilExit() } }
let deadline = Date().addingTimeInterval(5)
while !fm.fileExists(atPath: ready.path), receiver.isRunning, Date() < deadline {
    Thread.sleep(forTimeInterval: 0.01)
}
try require(fm.fileExists(atPath: ready.path), "receiver did not acquire lease")
try refuses(profile, .inUse)
try require(!CommanderProfileLease.forwardFolder(handoff, to: root.appendingPathComponent("Profile-B")), "handoff crossed profiles")
try require(!CommanderProfileLease.forwardFolder(URL(fileURLWithPath: "/unexpected"), to: profile), "rejected request acknowledged")
try require(CommanderProfileLease.forwardFolder(handoff, to: profile), "owner did not acknowledge the exact path")
let received = try Data(contentsOf: profile.appendingPathComponent("Received.txt"))
try require(received == Data(handoffPath.utf8), "handoff changed the literal UTF-8 path")
receiver.terminate(); receiver.waitUntilExit()
try require(!CommanderProfileLease.forwardFolder(handoff, to: profile), "dead owner still accepted handoff")
print("PASS real cross-process folder handoff, independent profile isolation, negative acknowledgment and stale owner refusal")

let bundle = "OpenCommander.ProfileLeaseTests." + UUID().uuidString
let alternateA = try CommanderProfile(path: profile.path, bundleIdentifier: bundle, reservedDirectories: [])
let alternateAlias = try CommanderProfile(path: alias.path, bundleIdentifier: bundle, reservedDirectories: [])
let alternateB = try CommanderProfile(path: root.appendingPathComponent("New Profile").path,
                                      bundleIdentifier: bundle, reservedDirectories: [])
defer {
    for alternate in [alternateA, alternateB] {
        alternate.defaults.removePersistentDomain(forName: alternate.namespace)
    }
}
try require(alternateA.directory == alternateAlias.directory && alternateA.namespace == alternateAlias.namespace,
            "alias split the profile")
try require(alternateA.namespace != alternateB.namespace, "independent profile shared preferences")
let key = "OpenCommanderProfileTest." + UUID().uuidString
alternateA.defaults.set("A", forKey: key)
alternateB.defaults.set("B", forKey: key)
try require(alternateAlias.defaults.string(forKey: key) == "A", "profile preference not persisted")
try require(alternateB.defaults.string(forKey: key) == "B" && UserDefaults.standard.object(forKey: key) == nil,
            "profile setting leaked to another profile or the standard domain")
let permissions = try fm.attributesOfItem(atPath: alternateB.directory.path)[.posixPermissions] as? NSNumber
try require(permissions?.intValue == 0o700, "alternate profile permissions")
for path in [root.path, profile.path, alias.path, profile.appendingPathComponent("subfolder").path] {
    let reserved = try? CommanderProfile(path: path, bundleIdentifier: bundle, reservedDirectories: [profile])
    try require(reserved == nil, "profile overlaps reserved state")
}
let unsafe = root.appendingPathComponent("Public")
try fm.createDirectory(at: unsafe, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
let publicProfile = try? CommanderProfile(path: unsafe.path, bundleIdentifier: bundle, reservedDirectories: [])
try require(publicProfile == nil, "public profile allowed")
let folder = alternateB.directory.path
let parsed = try CommanderProfile.extract(from: ["--left", folder, "--state-dir=" + profile.path, "--", "--state-dir"])
try require(parsed.path == profile.path && parsed.remainingArguments == ["--left", folder, "--", "--state-dir"],
            "profile option consumed folder or literal argument")
for args in [["--state-dir"], ["--state-dir="], ["--state-dir", "--left"], ["--state-dir", folder, "--state-dir=" + folder]] {
    let result = try? CommanderProfile.extract(from: args)
    try require(result == nil, "invalid profile option accepted")
}
print("PASS alternate profile arguments, aliases, separate preferences, private directories and reserved-state protection")
