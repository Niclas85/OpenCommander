import Foundation
import Darwin
setbuf(stdout, nil)
func require(_ test: Bool, _ message: String) { if !test { fatalError(message) } }
func rejects(_ body: () throws -> Void) { do { try body(); fatalError("unsafe lease accepted") } catch {} }

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--probe-held-lease" {
    let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    let profile = CloudConnection(name: "Synthetic", kind: "drive", remote: "other",
                                  configPath: root.appendingPathComponent("rclone.conf").path)
    let deadline = ProcessInfo.processInfo.systemUptime + 10
    var checks = 0
    let lease = try CloudConfigurationLease(profile, root: root.appendingPathComponent("pins")) {
        checks += 1
        // The first two checks precede the open. The third follows failed flock.
        if checks == 3 { try Data().write(to: root.appendingPathComponent("waited"), options: .withoutOverwriting) }
        guard ProcessInfo.processInfo.systemUptime < deadline else { throw CancellationError() }
    }
    try withExtendedLifetime(lease) {
        try Data(contentsOf: URL(fileURLWithPath: lease.profile.configPath))
            .write(to: root.appendingPathComponent("observed.conf"), options: .withoutOverwriting)
    }
    exit(0)
}
if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--probe-listing-identity" {
    let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    let mode = CommandLine.arguments[3]
    require(["timeout", "cancel"].contains(mode), "unknown identity test mode")
    let profile = CloudConnection(name: "Synthetic", kind: "drive", remote: "test",
                                  configPath: root.appendingPathComponent("rclone.conf").path)
    let cancelled = root.appendingPathComponent("identity-cancelled")
    var checks = 0
    do {
        _ = try CloudConfigurationLease.readIdentity(profile, root: root.appendingPathComponent("pins"),
                                                      timeout: mode == "timeout" ? 0.5 : 8) {
            checks += 1
            // The third check runs after the first failed lock attempt.
            if checks == 3 {
                try Data().write(to: root.appendingPathComponent("identity-waiting-" + mode), options: .withoutOverwriting)
            }
            if FileManager.default.fileExists(atPath: cancelled.path) { throw CancellationError() }
        }
        fatalError("identity check succeeded while the other process held the lock")
    } catch is CancellationError {
        require(mode == "cancel", "timeout was reported as cancellation")
    } catch {
        let failure = error as NSError
        require(mode == "timeout" && CloudProviderErrors.cooldown(failure) != nil &&
                failure.localizedDescription == "cloud_timeout", "lock timeout did not report a retryable read error")
    }
    exit(0)
}
if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--hold-token-publication" {
    let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    let phase = CommandLine.arguments[3]
    let profile = CloudConnection(name: "Synthetic", kind: "drive", remote: "test",
                                  configPath: root.appendingPathComponent("rclone.conf").path)
    let lease = try CloudConfigurationLease(profile, root: root.appendingPathComponent("pins"))
    try Data(contentsOf: root.appendingPathComponent("next.conf"))
        .write(to: URL(fileURLWithPath: lease.profile.configPath))
    try lease.commit { checkpoint in
        guard checkpoint == phase else { return }
        try Data().write(to: root.appendingPathComponent("held-" + phase), options: .withoutOverwriting)
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        while ProcessInfo.processInfo.systemUptime < deadline { Thread.sleep(forTimeInterval: 0.05) }
        throw CancellationError()
    }
    fatalError("the publication process should have been killed at its checkpoint")
}

let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("OpenCommander-Lease-Test-" + UUID().uuidString)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
defer { try? FileManager.default.removeItem(at: directory) }
let pins = directory.appendingPathComponent("pins"), source = directory.appendingPathComponent("rclone.conf")
func configuration(_ token: String = "SYNTHETIC_TOKEN", type: String = "drive", other: String = "untouched") -> Data {
    Data("[test]\ntype = \(type)\nclient_id = synthetic-client\ntoken = {\"access_token\":\"\(token)\"}\n[other]\ntype = drive\nclient_id = \(other)\ntoken = {\"access_token\":\"SYNTHETIC_OTHER\"}\n".utf8)
}
try configuration().write(to: source); chmod(source.path, 0o600)
let profile = CloudConnection(name: "Synthetic", kind: "drive", remote: "test", configPath: source.path)
var anchor = ""
do {
    let lease = try CloudConfigurationLease(profile, root: pins); anchor = lease.identity
    let initial = try Data(contentsOf: source), snapshot = try Data(contentsOf: URL(fileURLWithPath: lease.profile.configPath))
    require(lease.profile.configPath != source.path && initial == snapshot, "child is not using private snapshot")
    try configuration("SYNTHETIC_OWN_ROTATION").write(to: URL(fileURLWithPath: lease.profile.configPath)); chmod(lease.profile.configPath, 0o600)
    try lease.commit()
}
do { let lease = try CloudConfigurationLease(profile, root: pins); require(lease.identity == anchor, "own token rotation changes account pin") }
print("PASS private child snapshot, legitimate token rotation and persistent stable account identity")

let renewableSource = directory.appendingPathComponent("renewable.conf")
let renewable = CloudConnection(name: "Saved Google connection", kind: "drive", remote: "test",
                                configPath: renewableSource.path)
func renewableConfiguration(access: String, refresh: String?, expiry: String) throws -> Data {
    var token = ["access_token": access, "expiry": expiry]
    token["refresh_token"] = refresh
    let json = String(decoding: try JSONSerialization.data(withJSONObject: token, options: [.sortedKeys]), as: UTF8.self)
    return Data("[test]\r\ntype = drive\r\ntoken = \(json)\r\n[other]\r\ntype = drive\r\ntoken = {\"access_token\":\"SYNTHETIC_OTHER\"}\r\n".utf8)
}
let seeded = try renewableConfiguration(access: "stale-access", refresh: "saved-grant", expiry: "2099-01-01T00:00:00Z")
let rotatedConfiguration = try renewableConfiguration(access: "new-access", refresh: "new-grant", expiry: "2099-01-02T00:00:00Z")
try seeded.write(to: renewableSource)
require(chmod(renewableSource.path, 0o600) == 0, "renewable config permissions")
let rejectedAccess = CloudProviderErrors.savedSessionFailure(Data("googleapi: Error 401: Invalid Credentials".utf8))
let rejectedRefresh = CloudProviderErrors.savedSessionFailure(Data(#"oauth2: "invalid_grant" "Token has been expired or revoked.""#.utf8))
var renewableAnchor = ""
do {
    let lease = try CloudConfigurationLease(renewable, root: pins)
    renewableAnchor = lease.identity
    let snapshot = URL(fileURLWithPath: lease.profile.configPath)
    var attempts = 0
    let listed = try lease.retryRejectedRead(check: {}) {
        attempts += 1
        if attempts == 1 { throw rejectedAccess }
        let bytes = try Data(contentsOf: snapshot)
        let sections = try CloudConfigurationValidator.selectedSection(bytes, profile: renewable)
        let token = sections["token"] ?? ""
        require(token.contains("1970-01-02") && token.contains("saved-grant"), "retry must expire only the saved access token")
        require(try Data(contentsOf: renewableSource) == seeded, "artificial expiry escaped the snapshot")
        try rotatedConfiguration.write(to: snapshot)
        return ["test file"]
    }
    require(attempts == 2 && listed == ["test file"], "read must retry once after access token rejection")
    try lease.commit()
}
do {
    let lease = try CloudConfigurationLease(renewable, root: pins)
    let persisted = try Data(contentsOf: renewableSource)
    require(lease.identity == renewableAnchor && persisted == rotatedConfiguration,
            "a new lease must find the rotated credential under the same binding")
    let snapshot = URL(fileURLWithPath: lease.profile.configPath)
    var attempts = 0
    do {
        let _: [String] = try lease.retryRejectedRead(check: {}) {
            attempts += 1
            throw attempts == 1 ? rejectedAccess : rejectedRefresh
        }
        fatalError("revoked access was accepted")
    } catch {
        require(!CloudProviderErrors.rejectedAccessToken(error), "refresh rejection must request real reauthentication")
    }
    let restored = try Data(contentsOf: snapshot)
    require(attempts == 2 && restored == rotatedConfiguration, "failed renewal must remove the artificial expiry")
    try lease.commit()
    let accessOnly = try renewableConfiguration(access: "new-short-lived", refresh: nil, expiry: "2099-01-03T00:00:00Z")
    try accessOnly.write(to: snapshot)
    rejects { try lease.commit() }
    require(try Data(contentsOf: renewableSource) == rotatedConfiguration, "access-only response must not erase the saved credential")
}
print("PASS stale access renewal, restart uses the rotated credential, and revoked or dropped refresh cannot overwrite the saved grant")

let parallelProfiles = try (0..<4).map { index in
    let config = directory.appendingPathComponent("parallel-\(index).conf")
    try configuration("SYNTHETIC_PARALLEL_\(index)").write(to: config)
    require(chmod(config.path, 0o600) == 0, "parallel configuration permissions")
    return CloudConnection(name: "Parallel \(index)", kind: "drive", remote: "test", configPath: config.path)
}
for trial in 0..<32 {
    let sharedPins = directory.appendingPathComponent("parallel-pins-\(trial)", isDirectory: true)
    DispatchQueue.concurrentPerform(iterations: parallelProfiles.count * 4) { request in
        let index = request % parallelProfiles.count
        do {
            _ = try CloudConfigurationLease(parallelProfiles[index], root: sharedPins).identity
        } catch {
            fatalError("first-use configuration lease \(index) failed: \(error)")
        }
    }
    let createdPins = try FileManager.default.contentsOfDirectory(atPath: sharedPins.path).filter { $0.hasSuffix(".json") }
    require(createdPins.count == parallelProfiles.count, "each distinct connection must retain its pin")
    try FileManager.default.removeItem(at: sharedPins)
}
print("PASS four distinct connections can concurrently initialize a fresh private pin directory")
print("PASS concurrent first use of the same configuration reopens the existing private lock")

let unsafeLocks = directory.appendingPathComponent("unsafe-locks")
do { _ = try CloudConfigurationLease(profile, root: unsafeLocks).identity }
let lockNames = try FileManager.default.contentsOfDirectory(atPath: unsafeLocks.path).filter { $0.hasSuffix(".lock") }
require(lockNames.count == 1, "expected a single owned lock")
let unsafeLock = unsafeLocks.appendingPathComponent(lockNames[0])
try FileManager.default.removeItem(at: unsafeLock)
try FileManager.default.createSymbolicLink(at: unsafeLock, withDestinationURL: source)
rejects { _ = try CloudConfigurationLease(profile, root: unsafeLocks) }
try FileManager.default.removeItem(at: unsafeLock)
require(link(source.path, unsafeLock.path) == 0, "could not create hard-link fixture")
rejects { _ = try CloudConfigurationLease(profile, root: unsafeLocks) }
try FileManager.default.removeItem(at: unsafeLock)
require(mkfifo(unsafeLock.path, 0o600) == 0, "could not create FIFO fixture")
rejects { _ = try CloudConfigurationLease(profile, root: unsafeLocks) }
require(try Data(contentsOf: source) == configuration("SYNTHETIC_OWN_ROTATION"), "unsafe lock changed the config")
print("PASS lock lookup refuses symbolic links, hard links and FIFOs without changing credentials")

let child = Process()
child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
child.arguments = ["--probe-held-lease", directory.path]
let waited = directory.appendingPathComponent("waited")
let observed = directory.appendingPathComponent("observed.conf")
let crossProcessRotation = configuration("SYNTHETIC_CROSS_PROCESS_ROTATION")
do {
    let lease = try CloudConfigurationLease(profile, root: pins)
    try child.run()
    let deadline = ProcessInfo.processInfo.systemUptime + 8
    while !FileManager.default.fileExists(atPath: waited.path), child.isRunning,
          ProcessInfo.processInfo.systemUptime < deadline { Thread.sleep(forTimeInterval: 0.02) }
    require(FileManager.default.fileExists(atPath: waited.path) && child.isRunning &&
            !FileManager.default.fileExists(atPath: observed.path), "another process entered the held configuration")
    try crossProcessRotation.write(to: URL(fileURLWithPath: lease.profile.configPath))
    try lease.commit()
}
child.waitUntilExit()
require(child.terminationStatus == 0, "cross-process waiter failed")
require(try Data(contentsOf: observed) == crossProcessRotation, "waiter did not receive the published generation")
do { require(try CloudConfigurationLease(profile, root: pins).identity == anchor, "cross-process rotation changed the anchor") }
print("PASS processes serialize different remotes on one config and the waiter observes the committed generation")

do {
    let writer = try CloudConfigurationLease(profile, root: pins)
    try withExtendedLifetime(writer) {
        let contents = try Data(contentsOf: source)
        for mode in ["timeout", "cancel"] {
            let probe = Process()
            probe.executableURL = child.executableURL
            probe.arguments = ["--probe-listing-identity", directory.path, mode]
            try probe.run()
            defer { if probe.isRunning { probe.terminate(); probe.waitUntilExit() } }
            let waiting = directory.appendingPathComponent("identity-waiting-" + mode)
            let deadline = ProcessInfo.processInfo.systemUptime + 4
            while !FileManager.default.fileExists(atPath: waiting.path), probe.isRunning,
                  ProcessInfo.processInfo.systemUptime < deadline { Thread.sleep(forTimeInterval: 0.01) }
            require(FileManager.default.fileExists(atPath: waiting.path), "identity probe did not reach the held lock")
            if mode == "cancel" { try Data().write(to: directory.appendingPathComponent("identity-cancelled")) }
            while probe.isRunning, ProcessInfo.processInfo.systemUptime < deadline { Thread.sleep(forTimeInterval: 0.01) }
            require(!probe.isRunning && probe.terminationStatus == 0, "identity probe waited for the writer to release the lock")
            require(try Data(contentsOf: source) == contents, "identity probe changed the held configuration")
        }
    }
}
require(try CloudConfigurationLease.readIdentity(profile, root: pins) == anchor, "normal retry changed the pinned account")
print("PASS a held configuration lock gives a bounded identity timeout or cancellation; retry keeps the same identity")

for phase in ["pending", "published"] {
    let next = configuration("SYNTHETIC_PROCESS_DEATH_" + phase)
    try next.write(to: directory.appendingPathComponent("next.conf"))
    let writer = Process()
    writer.executableURL = child.executableURL
    writer.arguments = ["--hold-token-publication", directory.path, phase]
    try writer.run()
    let marker = directory.appendingPathComponent("held-" + phase)
    let deadline = ProcessInfo.processInfo.systemUptime + 8
    while !FileManager.default.fileExists(atPath: marker.path), writer.isRunning,
          ProcessInfo.processInfo.systemUptime < deadline { Thread.sleep(forTimeInterval: 0.02) }
    require(FileManager.default.fileExists(atPath: marker.path) && writer.isRunning, "writer missed its checkpoint")
    require(kill(writer.processIdentifier, SIGKILL) == 0, "could not stop owned writer")
    writer.waitUntilExit()
    require(writer.terminationReason == .uncaughtSignal && writer.terminationStatus == SIGKILL, "writer did not stop at checkpoint")
    let reopenDeadline = ProcessInfo.processInfo.systemUptime + 5
    let recovered = try CloudConfigurationLease(profile, root: pins) {
        guard ProcessInfo.processInfo.systemUptime < reopenDeadline else { throw CancellationError() }
    }
    require(recovered.identity == anchor, "process death changed the pinned account")
    let expected = phase == "pending" ? crossProcessRotation : next
    require(try Data(contentsOf: URL(fileURLWithPath: recovered.profile.configPath)) == expected,
            "restart selected the wrong credential generation")
}
print("PASS SIGKILL releases the configuration lock and both token-publication checkpoints recover the same anchor")

let rotated = try Data(contentsOf: source)
try configuration("SYNTHETIC_EXTERNAL_ACCOUNT").write(to: source); chmod(source.path, 0o600)
rejects { _ = try CloudConfigurationLease(profile, root: pins) }
require(try Data(contentsOf: source) == configuration("SYNTHETIC_EXTERNAL_ACCOUNT"), "external configuration overwritten")
try rotated.write(to: source); chmod(source.path, 0o600)
do {
    let lease = try CloudConfigurationLease(profile, root: pins)
    try configuration("SYNTHETIC_OWN_ROTATION", other: "other-account").write(to: URL(fileURLWithPath: lease.profile.configPath)); chmod(lease.profile.configPath, 0o600)
    rejects { try lease.commit() }
    require(try Data(contentsOf: source) == rotated, "unrelated configuration overwritten")
}
print("PASS external account switch and unexpected/unrelated backend changes refuse without replacing user config")
do {
    let lease = try CloudConfigurationLease(profile, root: pins)
    try configuration("SYNTHETIC_RACE").write(to: source); chmod(source.path, 0o600)
    rejects { try lease.checkSource() }; rejects { try lease.commit() }
    require(try Data(contentsOf: source) == configuration("SYNTHETIC_RACE"), "concurrent config switch lost")
}
try rotated.write(to: source); chmod(source.path, 0o600)
print("PASS in-flight config mutation fails before subsequent mutation or token publication")
for crashPhase in ["pending", "published"] {
    var expected = rotated
    do {
        let lease = try CloudConfigurationLease(profile, root: pins)
        let update = configuration("SYNTHETIC_CRASH_" + crashPhase)
        try update.write(to: URL(fileURLWithPath: lease.profile.configPath)); chmod(lease.profile.configPath, 0o600)
        rejects { try lease.commit { phase in if phase == crashPhase { throw CancellationError() } } }
        if crashPhase == "published" { expected = update }
    }
    do { let lease = try CloudConfigurationLease(profile, root: pins); require(lease.identity == anchor, "interrupted own rotation loses account") }
    require(try Data(contentsOf: source) == expected, "interrupted publication changed unexpected generation")
    // Use the now-current proven generation for the following scenario.
    if crashPhase == "pending" { require(expected == rotated, "pending publication not preserved") }
}
print("PASS restart recovers either side of atomic token-rotation publication without accepting another account")
let symlink = directory.appendingPathComponent("symlink.conf"); try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: source)
var linked = profile; linked.configPath = symlink.path
rejects { _ = try CloudConfigurationLease(linked, root: pins) }
do {
    let lease = try CloudConfigurationLease(profile, root: pins)
    rejects { _ = try CloudConfigurationLease(profile, root: pins, check: { throw CancellationError() }) }
    _ = lease.identity
}
for file in try FileManager.default.contentsOfDirectory(at: pins, includingPropertiesForKeys: nil) where file.pathExtension == "json" {
    let data = try Data(contentsOf: file)
    require(!String(decoding: data, as: UTF8.self).contains("SYNTHETIC"), "tokens entered account registry")
}
print("PASS symlink/unsafe config refusal, cancellation while waiting, bounded credential-free pin registry")

// A QA host referencing real credentials must share the app's pin registry.
// Separate registries correctly refuse each other's token publication; they
// are not an isolation boundary for two users of the same mutable config.
let sharedSource = directory.appendingPathComponent("shared.conf")
try configuration("SYNTHETIC_SHARED_ORIGINAL").write(to: sharedSource); chmod(sharedSource.path, 0o600)
var shared = profile; shared.configPath = sharedSource.path
let appPins = directory.appendingPathComponent("app-pins"), testPins = directory.appendingPathComponent("separate-test-pins")
do { _ = try CloudConfigurationLease(shared, root: appPins).identity }
var testIdentity = ""
do {
    let lease = try CloudConfigurationLease(shared, root: testPins); testIdentity = lease.identity
    try configuration("SYNTHETIC_SHARED_ROTATION").write(to: URL(fileURLWithPath: lease.profile.configPath)); chmod(lease.profile.configPath, 0o600)
    try lease.commit()
}
rejects { _ = try CloudConfigurationLease(shared, root: appPins) }
do { require(try CloudConfigurationLease(shared, root: testPins).identity == testIdentity, "own rotation lost its actual registry binding") }
require(try Data(contentsOf: sharedSource) == configuration("SYNTHETIC_SHARED_ROTATION"), "registry mismatch modified source config")
print("PASS separate registries cannot silently adopt another registry's token rotation; shared real configs require the same protected registry")

let reboundSource = directory.appendingPathComponent("rebind.conf"), reboundPins = directory.appendingPathComponent("rebind-pins")
try configuration("SYNTHETIC_REBIND_OLD").write(to: reboundSource); chmod(reboundSource.path, 0o600)
var rebound = profile; rebound.configPath = reboundSource.path
var beforeIdentity = ""
do { beforeIdentity = try CloudConfigurationLease(rebound, root: reboundPins).identity }
let originalPins = try FileManager.default.contentsOfDirectory(at: reboundPins, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
let originalPin = originalPins.first { $0.pathExtension == "json" }!
let originalPinData = try Data(contentsOf: originalPin)
var unrelated = rebound; unrelated.remote = "other"
var unrelatedIdentity = ""
do { unrelatedIdentity = try CloudConfigurationLease(unrelated, root: reboundPins).identity }
let unrelatedPins = try FileManager.default.contentsOfDirectory(at: reboundPins, includingPropertiesForKeys: nil).filter { $0 != originalPin && $0.pathExtension == "json" }
let unrelatedPinData = try unrelatedPins.map { try Data(contentsOf: $0) }
try configuration("SYNTHETIC_REBIND_NEW").write(to: reboundSource); chmod(reboundSource.path, 0o600)
let beforeRebindConfig = try Data(contentsOf: reboundSource)
let preview = try CloudConfigurationLease.previewRebind(rebound, root: reboundPins)
require(!String(decoding: preview, as: UTF8.self).contains("SYNTHETIC"), "credential in confirmation preview")
require(try Data(contentsOf: originalPin) == originalPinData, "preview changed account pin")
require(try Data(contentsOf: reboundSource) == beforeRebindConfig, "preview changed credentials")
rejects { _ = try CloudConfigurationLease(rebound, root: reboundPins) }
require(try FileManager.default.contentsOfDirectory(atPath: reboundPins.path).filter { $0.hasSuffix(".json") }.count == originalPins.count + unrelatedPins.count, "unconfirmed preview created archive or lease")
print("PASS rebind preview/cancel is readonly and credential-free; changed configuration remains refused until explicit confirmation")

let afterIdentity = try CloudConfigurationLease.confirmRebind(rebound, preview: preview, root: reboundPins)
require(afterIdentity != beforeIdentity, "rebind silently adopted old account's operations")
do { require(try CloudConfigurationLease(rebound, root: reboundPins).identity == afterIdentity, "confirmed identity not persistent") }
require(try Data(contentsOf: reboundSource) == beforeRebindConfig, "confirmation replaced user credentials")
let retired = try FileManager.default.contentsOfDirectory(at: reboundPins, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.contains("-retired-") }
require(retired.count == 1, "prior binding archive missing or duplicated")
require(try Data(contentsOf: retired[0]) == originalPinData, "old binding metadata not retained exactly")
do { require(try CloudConfigurationLease(unrelated, root: reboundPins).identity == unrelatedIdentity, "rebind changed unrelated remote's account anchor") }
for (index, url) in unrelatedPins.enumerated() { require(try Data(contentsOf: url) == unrelatedPinData[index], "rebind rewrote unrelated pin") }
print("PASS explicitly confirmed rebind creates a new persistent anchor, preserves credentials and retains prior metadata; old account/job identity does not match")

rejects { _ = try CloudConfigurationLease.confirmRebind(rebound, preview: preview, root: reboundPins) }
let currentPreview = try CloudConfigurationLease.previewRebind(rebound, root: reboundPins)
let unchangedIdentity = try CloudConfigurationLease.confirmRebind(rebound, preview: currentPreview, root: reboundPins)
require(unchangedIdentity == afterIdentity, "unchanged confirmation unnecessarily retired valid account")
require(try FileManager.default.contentsOfDirectory(at: reboundPins, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.contains("-retired-") }.count == 1, "idempotent confirmation created extra archive")
print("PASS stale confirmation refuses and unchanged confirmation is idempotent")

for scenario in ["pending", "published", "different-account"] {
    let source = directory.appendingPathComponent("confirm-interrupted-\(scenario).conf")
    let pins = directory.appendingPathComponent("confirm-interrupted-\(scenario)-pins")
    let before = configuration("SYNTHETIC_CONFIRMED_ROTATION_SOURCE")
    let after = configuration("SYNTHETIC_CONFIRMED_ROTATION_NEXT")
    try before.write(to: source); chmod(source.path, 0o600)
    var connection = profile
    connection.configPath = source.path
    let original: String
    do {
        let lease = try CloudConfigurationLease(connection, root: pins)
        original = lease.identity
        try after.write(to: URL(fileURLWithPath: lease.profile.configPath)); chmod(lease.profile.configPath, 0o600)
        rejects { try lease.commit { phase in
            if phase == (scenario == "published" ? "published" : "pending") { throw CancellationError() }
        } }
    }
    let unrelated = scenario == "different-account"
    if unrelated {
        try configuration("SYNTHETIC_CONFIRMED_ROTATION_EXTERNAL").write(to: source); chmod(source.path, 0o600)
        rejects { _ = try CloudConfigurationLease(connection, root: pins) }
    }
    let pinFiles = try FileManager.default.contentsOfDirectory(at: pins, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
    require(pinFiles.count == 1, "interrupted confirmation fixture must have exactly one binding")
    let pin = pinFiles[0]
    let priorConfig = try Data(contentsOf: source), priorPin = try Data(contentsOf: pin)
    let preview = try CloudConfigurationLease.previewRebind(connection, root: pins)
    require(try Data(contentsOf: pin) == priorPin && Data(contentsOf: source) == priorConfig,
            "preview repaired or replaced an interrupted binding before confirmation")
    let confirmed = try CloudConfigurationLease.confirmRebind(connection, preview: preview, root: pins)
    let reread = try Data(contentsOf: pin)
    let resolved = try JSONSerialization.jsonObject(with: reread) as? [String: Any]
    require((confirmed != original) == unrelated && resolved?["pending"] == nil,
            "pending token confirmation selected the wrong account anchor")
    require(try Data(contentsOf: source) == priorConfig, "pending confirmation rewrote credentials")
    let prior = try FileManager.default.contentsOfDirectory(at: pins, includingPropertiesForKeys: nil)
        .filter { $0.lastPathComponent.contains("-retired-") }
    require(prior.count == (unrelated ? 1 : 0), "pending confirmation discarded or unnecessarily archived a prior binding")
    if let retired = prior.first { require(try Data(contentsOf: retired) == priorPin, "pending binding archive changed") }
    do { require(try CloudConfigurationLease(connection, root: pins).identity == confirmed, "confirmed anchor failed after reopen") }
}
print("PASS explicit confirmation after interrupted token rotation preserves proven anchors and archives an unrecognised generation under a new anchor")

try configuration("SYNTHETIC_REBIND_RACE_A").write(to: reboundSource); chmod(reboundSource.path, 0o600)
let racingPreview = try CloudConfigurationLease.previewRebind(rebound, root: reboundPins)
let beforeRacePin = try Data(contentsOf: originalPin)
try configuration("SYNTHETIC_REBIND_RACE_B").write(to: reboundSource); chmod(reboundSource.path, 0o600)
rejects { _ = try CloudConfigurationLease.confirmRebind(rebound, preview: racingPreview, root: reboundPins) }
require(try Data(contentsOf: originalPin) == beforeRacePin, "confirmation race changed trusted account")
require(try Data(contentsOf: reboundSource) == configuration("SYNTHETIC_REBIND_RACE_B"), "confirmation race overwrote newer credentials")
var otherSection = rebound; otherSection.remote = "other"
rejects { _ = try CloudConfigurationLease.confirmRebind(otherSection, preview: racingPreview, root: reboundPins) }
rejects { _ = try CloudConfigurationLease.confirmRebind(rebound, preview: Data("not JSON".utf8), root: reboundPins) }
rejects { _ = try CloudConfigurationLease.confirmRebind(rebound, preview: Data(repeating: 0, count: 4097), root: reboundPins) }
print("PASS configuration race, cross-remote snapshot, malformed and oversized confirmations refuse without writes")

try beforeRebindConfig.write(to: reboundSource); chmod(reboundSource.path, 0o600)
let unsafeLink = directory.appendingPathComponent("rebind-link.conf")
try FileManager.default.createSymbolicLink(at: unsafeLink, withDestinationURL: reboundSource)
var unsafeRebind = rebound; unsafeRebind.configPath = unsafeLink.path
rejects { _ = try CloudConfigurationLease.previewRebind(unsafeRebind, root: reboundPins) }
chmod(reboundSource.path, 0o644)
rejects { _ = try CloudConfigurationLease.previewRebind(rebound, root: reboundPins) }
chmod(reboundSource.path, 0o600)
let pinLink = directory.appendingPathComponent("rebind-pins-link")
try FileManager.default.createSymbolicLink(at: pinLink, withDestinationURL: reboundPins)
rejects { _ = try CloudConfigurationLease.previewRebind(rebound, root: pinLink) }
for item in try FileManager.default.contentsOfDirectory(at: reboundPins, includingPropertiesForKeys: nil) {
    require(!String(decoding: try Data(contentsOf: item), as: UTF8.self).contains("SYNTHETIC"), "credential in retained binding metadata")
}
print("PASS rebind refuses symlink/public config and symlink registry; current/retired pins contain no credentials")

let unboundPins = directory.appendingPathComponent("unbound-pins")
let freshPreview = try CloudConfigurationLease.previewRebind(rebound, root: unboundPins)
require(!FileManager.default.fileExists(atPath: unboundPins.path), "preview created fresh registry")
let freshIdentity = try CloudConfigurationLease.confirmRebind(rebound, preview: freshPreview, root: unboundPins)
do { require(try CloudConfigurationLease(rebound, root: unboundPins).identity == freshIdentity, "fresh confirmed binding did not reopen") }
let freshPinURL = try FileManager.default.contentsOfDirectory(at: unboundPins, includingPropertiesForKeys: nil).first { $0.pathExtension == "json" }!
let validFreshPin = try Data(contentsOf: freshPinURL)
var pendingPin = try JSONSerialization.jsonObject(with: validFreshPin) as! [String: Any]
pendingPin["pending"] = String(repeating: "a", count: 64)
try JSONSerialization.data(withJSONObject: pendingPin).write(to: freshPinURL); chmod(freshPinURL.path, 0o600)
let pendingData = try Data(contentsOf: freshPinURL)
_ = try CloudConfigurationLease.previewRebind(rebound, root: unboundPins)
rejects { _ = try CloudConfigurationLease.confirmRebind(rebound, preview: freshPreview, root: unboundPins) }
require(try Data(contentsOf: freshPinURL) == pendingData, "preview or stale confirmation replaced pending rotation")
pendingPin["pending"] = String(repeating: "z", count: 64)
try JSONSerialization.data(withJSONObject: pendingPin).write(to: freshPinURL); chmod(freshPinURL.path, 0o600)
rejects { _ = try CloudConfigurationLease.previewRebind(rebound, root: unboundPins) }
try validFreshPin.write(to: freshPinURL); chmod(freshPinURL.path, 0o644)
rejects { _ = try CloudConfigurationLease.previewRebind(rebound, root: unboundPins) }
chmod(freshPinURL.path, 0o600)
print("PASS fresh binding reopens; preview and stale confirmation preserve pending rotation, invalid or unsafe pins are refused")

try FileManager.default.removeItem(at: freshPinURL)
let missingPinTarget = directory.appendingPathComponent("absent-pin-target.json")
try FileManager.default.createSymbolicLink(at: freshPinURL, withDestinationURL: missingPinTarget)
rejects { _ = try CloudConfigurationLease(rebound, root: unboundPins) }
require(try FileManager.default.destinationOfSymbolicLink(atPath: freshPinURL.path) == missingPinTarget.path,
        "Lease overwrote the dangling pin and silently created a new binding")
try FileManager.default.removeItem(at: freshPinURL)
require(mkfifo(freshPinURL.path, 0o600) == 0, "Could not create test FIFO pin")
rejects { _ = try CloudConfigurationLease(rebound, root: unboundPins) }
rejects { _ = try CloudConfigurationLease.previewRebind(rebound, root: unboundPins) }
try FileManager.default.removeItem(at: freshPinURL)
try validFreshPin.write(to: freshPinURL, options: .withoutOverwriting)
chmod(freshPinURL.path, 0o600)
do { require(try CloudConfigurationLease(rebound, root: unboundPins).identity == freshIdentity, "Valid binding did not reopen") }
print("PASS dangling pin and FIFO are refused without replacing the binding or blocking on a pipe")

// macOS Foundation and POSIX expose different spellings of the same standard
// temporary directory. Both must work without admitting user-created aliases.
guard let physicalDirectory = realpath(directory.path, nil) else { fatalError("fixture realpath missing") }
let physicalRoot = URL(fileURLWithPath: String(cString: physicalDirectory), isDirectory: true)
free(physicalDirectory)
let physicalPins = physicalRoot.appendingPathComponent("physical-pins")
let physicalPreview = try CloudConfigurationLease.previewRebind(rebound, root: physicalPins)
require(!FileManager.default.fileExists(atPath: physicalPins.path), "physical preview wrote registry")
let physicalIdentity = try CloudConfigurationLease.confirmRebind(rebound, preview: physicalPreview, root: physicalPins)
let foundationPins = directory.appendingPathComponent("physical-pins")
do { require(try CloudConfigurationLease(rebound, root: foundationPins).identity == physicalIdentity, "system temporary alias changed identity") }
require(try CloudConfigurationLease.confirmRebind(rebound,
    preview: CloudConfigurationLease.previewRebind(rebound, root: foundationPins), root: foundationPins) == physicalIdentity,
    "system temporary alias confirmation was not idempotent")
let parentAlias = directory.appendingPathComponent("user-parent-alias")
try FileManager.default.createSymbolicLink(at: parentAlias, withDestinationURL: physicalRoot)
rejects { _ = try CloudConfigurationLease.previewRebind(rebound, root: parentAlias.appendingPathComponent("absent/deeper-pins")) }
rejects { _ = try CloudConfigurationLease(rebound, root: parentAlias.appendingPathComponent("physical-pins")) }
require(try Data(contentsOf: reboundSource) == beforeRebindConfig, "alias checks modified credentials")
print("PASS physical and standard macOS temporary aliases preserve binding; arbitrary symlink parents remain refused, including missing descendants")

let physicalDownload = physicalRoot.appendingPathComponent("new-download.txt")
let temporaryAliasDownload = directory.appendingPathComponent("new-download.txt")
require(CloudConfigurationLease.permitsNewDownloadDestination(physicalDownload) &&
        CloudConfigurationLease.permitsNewDownloadDestination(temporaryAliasDownload),
        "download rejected the physical or system temporary-directory spelling")
require(!CloudConfigurationLease.permitsNewDownloadDestination(parentAlias.appendingPathComponent("new-download.txt")),
        "download accepted an arbitrary symlink parent")
let danglingDownload = physicalRoot.appendingPathComponent("dangling-download.txt")
try FileManager.default.createSymbolicLink(at: danglingDownload, withDestinationURL: physicalDownload)
require(!CloudConfigurationLease.permitsNewDownloadDestination(danglingDownload), "download accepted a dangling target symlink")
try Data("keep".utf8).write(to: physicalDownload, options: .withoutOverwriting)
require(!CloudConfigurationLease.permitsNewDownloadDestination(physicalDownload), "download accepted an existing file")
print("PASS cloud download allows physical and macOS temporary paths and refuses occupied or symlink targets")

// No real token/network: policy removes only a redundant preliminary backend
// probe. The actual account/namespace read and final lease commit remain.
do {
    let now = Date(timeIntervalSince1970: 1_793_782_800)
    let format = ISO8601DateFormatter()
    func token(_ expiry: String?) throws -> Data {
        var value = ["access_token": "SYNTHETIC_ACCESS", "token_type": "Bearer"]
        if let expiry { value["expiry"] = expiry }
        return try JSONSerialization.data(withJSONObject: value)
    }
    let fresh = try token(format.string(from: now.addingTimeInterval(3600)))
    require(!CloudStorageAccessTokenPolicy.needsRefresh(fresh, at: now), "fresh access token required a redundant backend launch")
    for expiry in [nil, "invalid", format.string(from: now), format.string(from: now.addingTimeInterval(59))] {
        require(CloudStorageAccessTokenPolicy.needsRefresh(try token(expiry), at: now), "expired/unknown expiry skipped normal refresh")
    }
    format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    require(!CloudStorageAccessTokenPolicy.needsRefresh(try token(format.string(from: now.addingTimeInterval(3600))), at: now), "fractional OAuth expiry was rejected")
    var reads = 0, refreshes = 0
    let value = try CloudStorageAccessTokenPolicy.resolve(refreshInitially: false, refresh: { refreshes += 1 }, read: { reads += 1; return "fresh namespace proof" })
    require(value == "fresh namespace proof" && reads == 1 && refreshes == 0, "fresh path skipped metadata proof or started backend")
    reads = 0; refreshes = 0
    let unauthorized = NSError(domain: "owned-test", code: 1, userInfo: [CloudStorageAccessTokenPolicy.statusKey: 401])
    _ = try CloudStorageAccessTokenPolicy.resolve(refreshInitially: false, refresh: { refreshes += 1 }, read: { () throws -> String in
        reads += 1; if reads == 1 { throw unauthorized }; return "refreshed namespace proof"
    })
    require(reads == 2 && refreshes == 1, "401 did not perform one normal refresh then a new metadata proof")
    reads = 0; refreshes = 0
    rejects { _ = try CloudStorageAccessTokenPolicy.resolve(refreshInitially: false, refresh: { refreshes += 1 }, read: { () throws -> String in reads += 1; throw unauthorized }) }
    require(reads == 2 && refreshes == 1, "repeated 401 looped or erased the error")
    reads = 0; refreshes = 0
    for status in [403, 429, 500] {
        rejects { _ = try CloudStorageAccessTokenPolicy.resolve(refreshInitially: false, refresh: { refreshes += 1 }, read: { () throws -> String in
            reads += 1; throw NSError(domain: "owned-test", code: 1, userInfo: [CloudStorageAccessTokenPolicy.statusKey: status])
        }) }
    }
    require(reads == 3 && refreshes == 0, "non-401 provider failure triggered credential retries")
    print("PASS storage metadata refresh: fresh/expired/fractional token expiry, mandatory actual namespace proof, one bounded401 retry and no403/429/500 refresh loops; no real credentials")
}

do {
    let root = directory.appendingPathComponent("token-policy")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let path = root.appendingPathComponent("rclone.conf"), now = Date(timeIntervalSince1970: 1_793_782_800)
    let format = ISO8601DateFormatter()
    func sourceBytes(_ lifetime: TimeInterval) throws -> Data {
        let value = try JSONSerialization.data(withJSONObject: ["access_token": "SYNTHETIC_POLICY", "token_type": "Bearer", "expiry": format.string(from: now.addingTimeInterval(lifetime))])
        let original = String(decoding: configuration(), as: UTF8.self)
        return Data(original.replacingOccurrences(of: #"{"access_token":"SYNTHETIC_TOKEN"}"#, with: String(decoding: value, as: UTF8.self)).utf8)
    }
    let original = try sourceBytes(3600)
    try original.write(to: path); chmod(path.path, 0o600)
    let connection = CloudConnection(name: "Synthetic expiry", kind: "drive", remote: "test", configPath: path.path)
    let lease = try CloudConfigurationLease(connection, root: root.appendingPathComponent("pins"))
    require(try !lease.storageTokenNeedsRefresh(at: now), "lease ignored fresh private token")
    let privatePath = URL(fileURLWithPath: lease.profile.configPath)
    try sourceBytes(0).write(to: privatePath); chmod(privatePath.path, 0o600)
    require(try lease.storageTokenNeedsRefresh(at: now), "lease policy read stale original token instead of its private refreshed snapshot")
    require(try Data(contentsOf: path) == original, "readonly token decision rewrote user's config")
    let changed = Data(String(decoding: try sourceBytes(3600), as: UTF8.self).replacingOccurrences(of: "client_id = synthetic-client", with: "client_id = changed-client").utf8)
    try changed.write(to: privatePath); chmod(privatePath.path, 0o600)
    rejects { _ = try lease.storageTokenNeedsRefresh(at: now) }
    print("PASS token refresh policy reads private lease, preserves original config and refuses unrelated backend binding changes")
}
