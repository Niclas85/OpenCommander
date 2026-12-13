import Foundation
import Darwin
func require(_ test: Bool, _ message: String) { if !test { fatalError(message) } }
func rejects(_ action: () throws -> Void) { do { try action(); fatalError("unsafe input accepted") } catch {} }
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--authorization-host-fixture" {
    let marker = URL(fileURLWithPath: CommandLine.arguments[2])
    guard marker.deletingLastPathComponent().path == "/private/tmp",
          marker.lastPathComponent.hasPrefix("OpenCommander-AuthHostFixture-"),
          let helper = ProcessInfo.processInfo.environment["OPENCOMMANDER_TEST_ARGUMENT_HELPER"] else { exit(2) }
    let runner = RcloneProcessRunner(argumentHelper: URL(fileURLWithPath: helper))
    let listener = """
        import signal, socket, sys, time

        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        with socket.socket() as listener:
            listener.bind(("127.0.0.1", 0))
            listener.listen()
            with open(sys.argv[1], "x") as ready:
                ready.write(str(listener.getsockname()[1]))
            time.sleep(12)
        """
    _ = try runner.run(URL(fileURLWithPath: "/usr/bin/python3"), ["-c", listener, marker.path],
        id: "authorization-host-fixture", timeout: 15, browser: { _ in }, setupKind: "drive")
    exit(0)
}
if CommandLine.arguments.contains("--bundled-icloud-runtime") {
    let runner = RcloneProcessRunner()
    let executable = try RcloneRuntime(runner: runner).executable(id: "signed-icloud-helper", flavor: .iCloudProof)
    let version = try runner.run(executable, ["version"], id: "signed-icloud-helper", timeout: 10, maximumOutput: 4096)
    require(String(decoding: version, as: UTF8.self).split(separator: "\n").first == "rclone v1.75.2-opencommander.2",
            "unexpected bundled iCloud executable version")
    print("PASS Release signing identity accepted through the actual bundled iCloud runtime loader")
    exit(0)
}
if CommandLine.arguments.contains("--invalid-bundled-icloud-runtime") {
    let runner = RcloneProcessRunner()
    let runtime = RcloneRuntime(runner: runner)
    do {
        _ = try runtime.executable(id: "invalid-icloud-helper", flavor: .iCloud)
        fatalError("invalid bundled runtime selected")
    } catch {
        require(error.localizedDescription == "cloud_runtime_unsafe", "invalid bundled runtime did not fail its signature check")
    }
    print("PASS actual iCloud runtime loader refuses a helper signed with the wrong identifier")
    exit(0)
}
if CommandLine.arguments.contains("--profile-concurrent-runtime") || CommandLine.arguments.contains("--profile-runtime-child") {
    guard let profile = try CommanderProfile.current.get(),
          profile.directory.deletingLastPathComponent().path == "/private/tmp",
          profile.directory.lastPathComponent.hasPrefix("OpenCommander-RuntimeConcurrent-") else {
        fatalError("Missing owned concurrent runtime profile")
    }
    let folder = profile.directory
    func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
    func waitFor(_ condition: () -> Bool, timeout: TimeInterval = 8) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { Thread.sleep(forTimeInterval: 0.025) }
        require(condition(), "Timed out waiting for the runtime fixture")
    }
    if let childFlag = CommandLine.arguments.firstIndex(of: "--profile-runtime-child") {
        require(CommandLine.arguments.indices.contains(childFlag + 1), "Missing runtime child phase")
        let phase = CommandLine.arguments[childFlag + 1]
        require(["first", "second", "cancelled"].contains(phase), "Unknown runtime child phase")
        let runner = RcloneProcessRunner()
        let runtime = RcloneRuntime(runner: runner)
        runtime.fetchFixture = { _, staged in
            try Data().write(to: file(phase + "-fetch"), options: .withoutOverwriting)
            try Data("owned partial".utf8).write(to: staged)
            if phase == "first" { waitFor { FileManager.default.fileExists(atPath: file("release").path) } }
            throw URLError(.networkConnectionLost)
        }
        try Data().write(to: file(phase + "-ready"), options: .withoutOverwriting)
        if phase == "cancelled" {
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { runner.cancel(phase) }
        }
        do {
            _ = try runtime.executable(id: phase)
            fatalError("Incomplete fixture was installed")
        } catch {
            require(phase == "cancelled" ? error is CancellationError : (error as? URLError)?.code == .networkConnectionLost,
                    "Wrong runtime failure")
        }
        exit(0)
    }
    func start(_ phase: String) throws -> Process {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--profile-runtime-child", phase, "--state-dir", folder.path]
        try child.run()
        return child
    }
    let first = try start("first")
    defer { if first.isRunning { first.terminate() } }
    waitFor { FileManager.default.fileExists(atPath: file("first-fetch").path) }
    let runtimeFolder = file("Runtime")
    let fm = FileManager.default
    let firstStage = try fm.contentsOfDirectory(at: runtimeFolder, includingPropertiesForKeys: nil)
        .first { $0.lastPathComponent.hasPrefix("download-") }!
    let cancelled = try start("cancelled")
    defer { if cancelled.isRunning { cancelled.terminate() } }
    waitFor { !cancelled.isRunning }
    require(cancelled.terminationStatus == 0 && !FileManager.default.fileExists(atPath: file("cancelled-fetch").path),
            "Cancelled waiter started provisioning")
    let second = try start("second")
    defer { if second.isRunning { second.terminate() } }
    waitFor { FileManager.default.fileExists(atPath: file("second-ready").path) }
    Thread.sleep(forTimeInterval: 1)
    let concurrentFetch = FileManager.default.fileExists(atPath: file("second-fetch").path)
    let killOwner = CommandLine.arguments.contains("--kill-runtime-owner")
    let unknownStage = runtimeFolder.appendingPathComponent("download-" + UUID().uuidString)
    let linkedStage = runtimeFolder.appendingPathComponent("download-" + UUID().uuidString)
    let hardlinkStage = runtimeFolder.appendingPathComponent("download-" + UUID().uuidString)
    let outside = file("unrelated")
    let unrelatedBytes = Data("unrelated fixture bytes".utf8)
    if killOwner {
        try fm.createDirectory(at: unknownStage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try unrelatedBytes.write(to: unknownStage.appendingPathComponent("unexpected"), options: .withoutOverwriting)
        try fm.createDirectory(at: outside, withIntermediateDirectories: false)
        try unrelatedBytes.write(to: outside.appendingPathComponent("version"), options: .withoutOverwriting)
        try fm.createSymbolicLink(at: linkedStage, withDestinationURL: outside)
        try fm.createDirectory(at: hardlinkStage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try fm.linkItem(at: outside.appendingPathComponent("version"), to: hardlinkStage.appendingPathComponent("version"))
        require(first.isRunning && kill(first.processIdentifier, SIGKILL) == 0, "Could not stop the owned runtime child")
    } else {
        try Data().write(to: file("release"), options: .withoutOverwriting)
    }
    waitFor { !first.isRunning && !second.isRunning }
    require(!concurrentFetch, "Two processes provisioned the same runtime simultaneously")
    require(killOwner ? first.terminationReason == .uncaughtSignal && first.terminationStatus == SIGKILL : first.terminationStatus == 0,
            "Unexpected installer child termination")
    require(second.terminationStatus == 0 &&
            FileManager.default.fileExists(atPath: file("second-fetch").path), "Waiting profile did not get its own retry")
    for name in ["rclone", "binary-sha256.txt"] {
        require(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("Runtime/" + name).path),
                "Interrupted installers published partial runtime data")
    }
    if killOwner {
        require(!fm.fileExists(atPath: firstStage.path), "Dead installer left its download stage behind after retry")
        require(try Data(contentsOf: unknownStage.appendingPathComponent("unexpected")) == unrelatedBytes &&
                (try fm.destinationOfSymbolicLink(atPath: linkedStage.path)) == outside.path &&
                (try Data(contentsOf: hardlinkStage.appendingPathComponent("version"))) == unrelatedBytes &&
                (try Data(contentsOf: outside.appendingPathComponent("version"))) == unrelatedBytes,
                "Runtime cleanup touched unexpected or linked staging data")
        print("PASS crashed download stage reclaimed while unknown and linked data remain")
    }
    print(killOwner ? "PASS runtime installer process death releases the lease for the waiting process" :
          "PASS concurrent processes serialize provisioning for the same runtime profile")
    print("PASS cancelled runtime waiter never starts a download")
    exit(0)
}
if CommandLine.arguments.contains("--profile-runtime") {
    guard let profile = try CommanderProfile.current.get() else { fatalError("Missing owned test profile") }
    let expected = profile.directory.appendingPathComponent("Runtime", isDirectory: true)
    let runtime = RcloneRuntime(runner: RcloneProcessRunner())
    require(runtime.root.standardizedFileURL == expected.standardizedFileURL, "Alternate profile used the production runtime directory")
    var requests = 0
    runtime.fetchFixture = { url, file in
        require(url.absoluteString == "https://downloads.rclone.org/version.txt", "Unexpected runtime request")
        require(file.deletingLastPathComponent().deletingLastPathComponent().path == expected.path,
                "Runtime download staging escaped the test profile")
        requests += 1
        try Data("unverified partial data".utf8).write(to: file)
        throw URLError(.networkConnectionLost)
    }
    do {
        _ = try runtime.executable(id: "isolated-profile-fault")
        fatalError("Incomplete profile runtime was installed")
    } catch {
        require((error as? URLError)?.code == .networkConnectionLost, "Profile download failure was lost")
    }
    require(requests == 1, "Alternate profile did not attempt its own runtime setup")
    require(try FileManager.default.contentsOfDirectory(atPath: expected.path) == ["install.lock"],
            "Failed profile setup left executable or staging files")
    print("PASS alternate profile provisions its own runtime and removes incomplete downloads")
    if CommandLine.arguments.contains("--install") {
        runtime.fetchFixture = nil
        let binary = try runtime.executable(id: "isolated-profile-install")
        require(binary.deletingLastPathComponent().path == expected.path, "Verified executable escaped its profile")
        let reopened = try RcloneRuntime(runner: RcloneProcessRunner()).executable(id: "isolated-profile-reopen")
        require(reopened == binary, "Reopened profile did not verify its own runtime")
        print("PASS alternate profile installs and verifies its own official runtime on reopen")
    }
    exit(0)
}
let profile = CloudConnection(name: "Drive", kind: "drive", remote: "OpenCommander", root: "Ordner", configPath: "/private/tmp/own.conf")
let sessionSuite = "OpenCommander-Session-Test-" + UUID().uuidString
let sessionDefaults = UserDefaults(suiteName: sessionSuite)!
defer { sessionDefaults.removePersistentDomain(forName: sessionSuite) }
let onlineSession = OnlinePaneSession(location: "cloud://" + UUID().uuidString, components: ["Grüsse", "Sub"])
onlineSession.save("1", defaults: sessionDefaults)
require(OnlinePaneSession.load("1", defaults: sessionDefaults) == onlineSession, "online navigation not persisted")
require(OnlinePaneSession.load("2", defaults: sessionDefaults) == nil, "pane sessions mixed")
for bad in ["..", "a/b", "a\\b", "", "a\u{0}"] {
    require(!OnlinePaneSession(location: onlineSession.location, components: [bad]).valid, "unsafe saved online path")
}
require(!OnlinePaneSession(location: "https://untrusted.invalid", components: []).valid, "external URL accepted as saved connection")
require(!OnlinePaneSession(location: "cloud://not-a-uuid", components: []).valid, "invalid connection identifier")
let sessionJSON = String(decoding: try JSONEncoder().encode(onlineSession), as: UTF8.self)
require(!sessionJSON.contains("token") && !sessionJSON.contains("password") && !sessionJSON.contains("configPath"), "navigation persisted credentials")
print("PASS per-pane online navigation persistence, Unicode and unsafe/malformed reference refusal without credentials")
var renamedProfile = profile
renamedProfile.name = "Drive – neuer Name"
require(renamedProfile.isNameOnlyChange(from: profile), "A display rename was treated as a connection change")
require(!profile.isNameOnlyChange(from: profile), "An explicit retest of unchanged settings was treated as a rename")
for changed in [CloudConnection(id: profile.id, name: renamedProfile.name, kind: profile.kind, remote: "OtherRemote", root: profile.root, configPath: profile.configPath),
                CloudConnection(id: profile.id, name: renamedProfile.name, kind: "dropbox", remote: profile.remote, root: profile.root, configPath: profile.configPath),
                CloudConnection(id: profile.id, name: renamedProfile.name, kind: profile.kind, remote: profile.remote, root: "OtherRoot", configPath: profile.configPath),
                CloudConnection(id: profile.id, name: renamedProfile.name, kind: profile.kind, remote: profile.remote, root: profile.root, configPath: "/private/tmp/other.conf"),
                CloudConnection(name: renamedProfile.name, kind: profile.kind, remote: profile.remote, root: profile.root, configPath: profile.configPath)] {
    require(!changed.isNameOnlyChange(from: profile), "Connection authority change bypassed verification")
}
let otherSession = OnlinePaneSession(location: "onedrive-online", components: ["Other"])
otherSession.save("2", defaults: sessionDefaults)
for pane in ["1", "2"] { OnlinePaneSession.discard(pane, forLocation: onlineSession.location, defaults: sessionDefaults) }
require(OnlinePaneSession.load("1", defaults: sessionDefaults) == nil, "Unlinked route survived in navigation preferences")
require(OnlinePaneSession.load("2", defaults: sessionDefaults) == otherSession, "Unlink removed a different pane's route")
print("PASS cloud display rename preserves exact binding fields and unlink clears only matching saved sessions")
do {
    let connectionKey = CloudConnection.defaultsKey
    let encoded = try JSONEncoder().encode(profile)
    let intact = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
    var missingRoot = intact
    let unavailableID = UUID().uuidString
    missingRoot["id"] = unavailableID
    missingRoot.removeValue(forKey: "root")
    sessionDefaults.set(try JSONSerialization.data(withJSONObject: [missingRoot, intact]), forKey: connectionKey)
    require(CloudConnection.load(defaults: sessionDefaults) == [profile],
            "A damaged stored cloud profile hid a valid neighbor or gained drive-root access")
    try CloudConnection.save([renamedProfile], defaults: sessionDefaults)
    let saved = sessionDefaults.data(forKey: connectionKey)!
    let values = try JSONSerialization.jsonObject(with: saved) as! [[String: Any]]
    require(CloudConnection.load(defaults: sessionDefaults) == [renamedProfile] &&
            values.count == 2 && NSDictionary(dictionary: values[1]) == NSDictionary(dictionary: missingRoot),
            "Updating an intact connection deleted or changed an unreadable record")
    var collision = profile
    collision.id = unavailableID.lowercased()
    rejects { try CloudConnection.save([collision], defaults: sessionDefaults) }
    require(sessionDefaults.data(forKey: connectionKey) == saved, "An ambiguous cloud identity changed stored profiles")
    let malformed = Data("[{".utf8)
    sessionDefaults.set(malformed, forKey: connectionKey)
    rejects { try CloudConnection.save([profile], defaults: sessionDefaults) }
    require(sessionDefaults.data(forKey: connectionKey) == malformed, "A malformed registry was overwritten")
}
print("PASS saved cloud profiles isolate unreadable entries, preserve them on save and refuse identity collisions")
let args = try RcloneCommandPlan.arguments(profile: profile, operation: "upload", path: "--config=evil.txt", local: URL(fileURLWithPath: "/private/tmp/Test ä.txt"))
require(args.suffix(3) == ["--", "/private/tmp/Test ä.txt", "OpenCommander:Ordner/--config=evil.txt"], "path escaped into CLI flags")
require(args.contains("--immutable") && args.contains("--low-level-retries"), "guardrails absent")
for path in ["../evil", "/absolute", "a//b", "a/./b", "a/../b", "a\0b"] {
    rejects { _ = try RcloneCommandPlan.arguments(profile: profile, operation: "list", path: path) }
}
rejects { _ = try RcloneCommandPlan.arguments(profile: profile, operation: "purge", path: "folder") }
rejects { _ = try RcloneCommandPlan.arguments(profile: profile, operation: "rename", path: "folder", destination: "folder/sub") }
rejects { _ = try RcloneCommandPlan.arguments(profile: profile, operation: "deletefile", path: "") }
let literal = try profile.address("a:b\n*.txt")
require(literal == "OpenCommander:Ordner/a:b\n*.txt", "valid cloud filename changed")
print("PASS cloud profile validation, argument boundaries, immutable writes, non-replay and safe root/cycle refusal")
var unicodeApple = profile
unicodeApple.kind = "iclouddrive"
unicodeApple.root = "Gru\u{308}sse"
let decomposedName = "Pru\u{308}fung.txt"
let expectedApple = "OpenCommander:Grüsse/Prüfung.txt"
require(Array(try unicodeApple.address(decomposedName).utf8) == Array(expectedApple.utf8), "iCloud wire path not NFC")
let appleRename = try RcloneCommandPlan.arguments(profile: unicodeApple, operation: "rename", path: decomposedName, destination: "Zwe\u{308}i.txt")
require(Array(appleRename[appleRename.count - 2].utf8) == Array(expectedApple.utf8), "iCloud rename source not NFC")
require(Array(appleRename.last!.utf8) == Array("OpenCommander:Grüsse/Zwëi.txt".utf8), "iCloud rename destination not NFC")
for provider in ["drive", "dropbox", "onedrive"] {
    var literalProfile = unicodeApple; literalProfile.kind = provider
    require(Array(try literalProfile.address(decomposedName).utf8) == Array(("OpenCommander:" + unicodeApple.root + "/" + decomposedName).utf8), "non-iCloud spelling changed")
}
print("PASS iCloud NFC source/destination wire paths and unchanged literal names for other providers")
var dropboxProfile = profile; dropboxProfile.kind = "dropbox"
for operation in ["copy", "copytree", "renametree", "upload", "download", "list"] {
    let plan = try RcloneCommandPlan.arguments(profile: dropboxProfile, operation: operation,
        path: "Source", destination: "Destination", local: URL(fileURLWithPath: "/private/tmp/fixture"))
    require(plan.contains("--transfers") && plan[plan.firstIndex(of: "--transfers")! + 1] == "1", "Dropbox concurrent writes enabled")
    require(plan.contains("--dropbox-batch-mode") && plan[plan.firstIndex(of: "--dropbox-batch-mode")! + 1] == "sync", "Dropbox asynchronous commit enabled")
    require(plan[plan.firstIndex(of: "--retries")! + 1] == "1", "Dropbox mutation retry silently enabled")
    if operation == "copy" || operation == "copytree" {
        require(plan.contains("--disable") && plan[plan.firstIndex(of: "--disable")! + 1] == "Copy", "Dropbox fragile server copy enabled")
    }
}
for code in ["from_write/too_many_write_operations/", "too_many_requests/."] {
    let failure = CloudProviderErrors.classify(Data((code + " SYNTHETIC_SECRET").utf8))
    require(CloudProviderErrors.cooldown(failure) == 15 && failure.localizedDescription == "cloud_rate_limited", "Dropbox namespace contention not classified")
    require(!failure.localizedDescription.contains("SYNTHETIC"), "Dropbox error leaked provider response")
}
print("PASS Dropbox writes serialized with synchronous completion; namespace contention sanitized without automatic mutation retry")
func validateConfig(_ body: String, kind: String = "drive") throws {
    var selected = profile; selected.kind = kind
    try CloudConfigurationValidator.validate(Data(body.utf8), profile: selected)
}
for body in ["[OpenCommander]\ntype = drive\n", "[OpenCommander]\ntype = drive\ntoken = invalid-json\n",
             "[OpenCommander]\ntype = drive\ntoken = {\"access_token\":\"\"}\n",
             "[Other]\ntype = drive\ntoken = {\"access_token\":\"synthetic\"}\n",
             "RCLONE_ENCRYPT_V0:\nopaque", "[OpenCommander]\ntype = drive\ntype = drive\n",
             "[OpenCommander]\ntype = drive\n[OpenCommander]\ntoken = {}\n"] {
    rejects { try validateConfig(body) }
}
try validateConfig("[OpenCommander]\ntype = drive\ntoken = {\"access_token\":\"synthetic\"}\n")
rejects { try validateConfig("[OpenCommander]\ntype = onedrive\ntoken = {\"access_token\":\"synthetic\"}\n", kind: "onedrive") }
try validateConfig("[OpenCommander]\ntype = onedrive\ntoken = {\"access_token\":\"synthetic\"}\ndrive_id = synthetic-drive\ndrive_type = personal\n", kind: "onedrive")
let pcloudConfig = "[OpenCommander]\ntype = pcloud\ntoken = {\"access_token\":\"synthetic\"}\n"
try validateConfig(pcloudConfig, kind: "pcloud")
for host in ["api.pcloud.com", "eapi.pcloud.com"] {
    try validateConfig(pcloudConfig + "hostname = \(host)\n", kind: "pcloud")
}
for override in ["hostname = eapi.pcloud.com.example.invalid", "hostname = api.pcloud.com:8443",
                 "auth_url = https://example.invalid/authorize", "token_url = https://example.invalid/token",
                 "password = synthetic", "client_credentials = true"] {
    rejects { try validateConfig(pcloudConfig + override + "\n", kind: "pcloud") }
}
rejects { try validateConfig("[OpenCommander]\ntype = pcloud\n", kind: "pcloud") }
let pcloudQuestion = try CloudSetupQuestion.decode(
    Data(#"{"State":"*oauth-islocal,,,","Option":{"Name":"config_is_local"}}"#.utf8), kind: "pcloud")
require(pcloudQuestion.automaticAnswer(kind: "pcloud") == "true", "pCloud setup did not continue to local browser")
var pcloudProfile = profile
pcloudProfile.kind = "pcloud"
require(pcloudProfile.providerDisplayName == "pCloud", "pCloud provider name missing")
let pcloudList = try RcloneCommandPlan.arguments(profile: pcloudProfile, operation: "list", path: "Grüsse")
require(pcloudList.first == "lsjson" && pcloudList.last == "OpenCommander:Ordner/Grüsse", "pCloud listing bypassed the saved root")
print("PASS pCloud browser setup, US/EU account configs, unsafe overrides and scoped file listing")
let syntheticObscured = Data(repeating: 43, count: 24).base64EncodedString()
let apple = "[OpenCommander]\ntype = iclouddrive\napple_id = test@example.invalid\npassword = \(syntheticObscured)\n"
rejects { try validateConfig(apple, kind: "iclouddrive") }
rejects { try validateConfig(apple + "trust_token = synthetic\n", kind: "iclouddrive") }
let verifiedApple = apple + "trust_token = synthetic\ncookies = synthetic\n"
try validateConfig(verifiedApple, kind: "iclouddrive")
try validateConfig(verifiedApple + "service = drive\n", kind: "iclouddrive")
try validateConfig(verifiedApple + "[Photos]\ntype = iclouddrive\nservice = photos\n", kind: "iclouddrive")
for service in ["photos", "unknown", ""] {
    do {
        try validateConfig(verifiedApple + "service = \(service)\n", kind: "iclouddrive")
        fatalError("Non-Drive iCloud service accepted as Drive")
    } catch let error as NSError {
        require(error.domain == "OpenCommander.Cloud" && error.localizedDescription == "cloud_icloud_drive_required",
                "iCloud service mismatch must have a specific message")
    }
}
require(!CloudConfigurationValidator.obscured("plaintext!") && !CloudConfigurationValidator.obscured(""), "plaintext accepted as obscure wire format")
print("PASS cloud setup validation: selected account, OAuth token, OneDrive drive, iCloud encoded password/device verification, malformed config refusal")
for operation in ["list", "stat"] {
    require(try RcloneCommandPlan.arguments(profile: unicodeApple, operation: operation, path: "File.txt").contains("--metadata"),
            "iCloud listing did not request optional server revision metadata")
    require(!(try RcloneCommandPlan.arguments(profile: profile, operation: operation, path: "File.txt").contains("--metadata")),
            "iCloud metadata flags affected another provider")
}
func listing(_ revision: String? = nil, id: String = "same-object") throws -> RcloneListingItem {
    var row: [String: Any] = ["Name": "File.txt", "Path": "File.txt", "IsDir": false, "Size": 8,
                             "ModTime": "2026-12-01T00:00:00Z", "ID": id]
    if let revision { row["Metadata"] = ["icloud-etag": revision] }
    return try JSONDecoder().decode(RcloneListingItem.self, from: JSONSerialization.data(withJSONObject: row))
}
let initialICloud = try listing("first")
let changedICloud = try listing("second")
let legacyICloud = try listing()
require(try initialICloud.listingVersion(includeICloudRevision: true) != changedICloud.listingVersion(includeICloudRevision: true),
        "same-sized iCloud revision changed without changing the fingerprint")
require(try initialICloud.listingVersion() == changedICloud.listingVersion() &&
        legacyICloud.listingVersion() == legacyICloud.listingVersion(includeICloudRevision: true),
        "optional iCloud revision changed a legacy or other-provider fingerprint")
for invalid in ["", "bad\nrevision", String(repeating: "a", count: 1025)] {
    rejects { _ = try listing(invalid).listingVersion(includeICloudRevision: true) }
}
rejects { _ = try listing("first", id: "").listingVersion(includeICloudRevision: true) }
print("PASS optional iCloud file revision affects only its own verified listing fingerprint")
let proofPlan = try RcloneCommandPlan.arguments(profile: unicodeApple, operation: "icloud-path-proof", path: "--config=evil.txt")
require(Array(proofPlan.prefix(3)) == ["backend", "opencommander-path-proof", "--json"] &&
        Array(proofPlan.suffix(3)) == ["--", "OpenCommander:", "Grüsse/--config=evil.txt"], "iCloud proof escaped fixed root or positional arguments")
var unrootedApple = unicodeApple
unrootedApple.root = ""
require(try RcloneCommandPlan.arguments(profile: unrootedApple, operation: "icloud-path-proof", path: "").last == "", "iCloud proof dropped the empty root argument")
rejects { _ = try RcloneCommandPlan.arguments(profile: profile, operation: "icloud-path-proof", path: "") }
rejects { _ = try RcloneCommandPlan.arguments(profile: unicodeApple, operation: "icloud-path-proof", path: "bad\\name") }
rejects { _ = try RcloneCommandPlan.arguments(profile: unicodeApple, operation: "icloud-path-proof", path: "test", destination: "other") }
var injectedApple = unicodeApple
injectedApple.remote = "OpenCommander,service=photos"
rejects { _ = try RcloneCommandPlan.arguments(profile: injectedApple, operation: "icloud-path-proof", path: "test") }

let accountScope = "icloud:" + String(repeating: "a", count: 64)
let folderID = "FOLDER::com.apple.CloudDocs::folder-one"
let fileID = "FILE::com.apple.CloudDocs::file-one"
let proofData: [String: Any] = ["version": 1, "namespace": accountScope, "components": ["Grüsse", "Prüfung.txt"],
    "itemID": fileID, "parentID": folderID, "directory": false, "etag": "server-revision"]
func decodeICloudProof(_ fields: [String: Any], path: String = "GRÜSSE/" + decomposedName) throws -> ICloudBackendPathProof {
    try ICloudBackendPathProof.decode(JSONSerialization.data(withJSONObject: fields), requestedPath: path)
}
let pathProof = try decodeICloudProof(proofData)
let provedRoot = try pathProof.storageRoot(configurationIdentity: "binding", entry: true)
require(provedRoot.namespace == accountScope && provedRoot.entryProviderID == fileID && provedRoot.entryParentProviderID == folderID &&
        provedRoot.entryRevision == "server-revision" && provedRoot.components == ["Grüsse", "Prüfung.txt"] &&
        provedRoot.directoryProviderID == nil, "iCloud proof did not preserve canonical storage and file identity")
rejects { _ = try pathProof.storageRoot(configurationIdentity: "binding", entry: false) }
for (key, value) in [("version", 2 as Any), ("namespace", accountScope + "\n"), ("itemID", folderID),
                     ("parentID", ICloudBackendPathProof.rootID), ("parentID", fileID), ("etag", ""),
                     ("components", ["Grüsse", "Different.txt"])] {
    var fields = proofData; fields[key] = value
    rejects { _ = try decodeICloudProof(fields) }
}
let row: [String: Any] = ["Name": "Prüfung.txt", "Path": "Prüfung.txt", "IsDir": false, "Size": 8,
                          "ID": fileID, "Metadata": ["icloud-etag": "server-revision"]]
try pathProof.validateListing(JSONSerialization.data(withJSONObject: [row]))
rejects { try pathProof.validateListing(JSONSerialization.data(withJSONObject: [row, row])) }
for (key, value) in [("ID", "FILE::com.apple.CloudDocs::other" as Any), ("Metadata", ["icloud-etag": "changed"]),
                     ("Metadata", [:]), ("Path", "elsewhere/Prüfung.txt")] {
    var fields = row; fields[key] = value
    rejects { try pathProof.validateListing(JSONSerialization.data(withJSONObject: [fields])) }
}
let folderProof = try decodeICloudProof(["version": 1, "namespace": accountScope, "components": ["Grüsse"],
    "itemID": folderID, "parentID": ICloudBackendPathProof.rootID, "directory": true, "etag": "folder-revision"], path: "Grüsse")
let folderRow: [String: Any] = ["Name": "Grüsse", "Path": "Grüsse", "IsDir": true, "Size": -1, "ID": folderID + "#folder-revision"]
try folderProof.validateListing(JSONSerialization.data(withJSONObject: [folderRow]))
let directoryRoot = try folderProof.storageRoot(configurationIdentity: "binding", entry: false)
require(directoryRoot.directoryProviderID == folderID && directoryRoot.entryRevision == nil, "iCloud folder root mixed directory and terminal identity")
let nestedID = "FOLDER::com.apple.CloudDocs::nested"
let nested = ICloudBackendTreeProof.Entry(path: "Ordner", itemID: nestedID, parentID: folderID, directory: true, etag: "nested-version")
let leaf = ICloudBackendTreeProof.Entry(path: "Ordner/Prüfung.txt", itemID: fileID, parentID: nestedID, directory: false, etag: "file-version")
func treeBytes(_ entries: [ICloudBackendTreeProof.Entry], version: Int = 1) throws -> Data {
    try JSONEncoder().encode(ICloudBackendTreeProof(version: version, root: folderProof, entries: entries))
}
let correctTree = try treeBytes([nested, leaf])
require(try ICloudBackendTreeProof.decode(correctTree, requestedPath: "GRU\u{308}SSE").entries == [nested, leaf], "iCloud tree lost private lineage or normalization")
require(try ICloudBackendTreeProof.decode(treeBytes([]), requestedPath: "Grüsse").entries.isEmpty, "empty iCloud folder was rejected")
rejects { _ = try ICloudBackendTreeProof.decode(correctTree, requestedPath: "Other") }
rejects { _ = try ICloudBackendTreeProof.decode(treeBytes([nested, leaf], version: 2), requestedPath: "Grüsse") }
rejects { _ = try ICloudBackendTreeProof.decode(treeBytes([leaf]), requestedPath: "Grüsse") }
for badLeaf in [
    ICloudBackendTreeProof.Entry(path: leaf.path, itemID: fileID, parentID: folderID, directory: false, etag: "valid"),
    ICloudBackendTreeProof.Entry(path: leaf.path, itemID: fileID, parentID: nestedID, directory: true, etag: "valid"),
    ICloudBackendTreeProof.Entry(path: leaf.path, itemID: fileID, parentID: nestedID, directory: false, etag: ""),
    ICloudBackendTreeProof.Entry(path: "Ordner/../anderes.txt", itemID: fileID, parentID: nestedID, directory: false, etag: "valid")
] {
    rejects { _ = try ICloudBackendTreeProof.decode(treeBytes([nested, badLeaf]), requestedPath: "Grüsse") }
}
let folded = ICloudBackendTreeProof.Entry(path: "ORDNER/PRÜFUNG.TXT", itemID: fileID + "-other", parentID: nestedID, directory: false, etag: "file-version")
rejects { _ = try ICloudBackendTreeProof.decode(treeBytes([nested, leaf, folded]), requestedPath: "Grüsse") }
rejects { _ = try RcloneCommandPlan.arguments(profile: unrootedApple, operation: "icloud-tree-proof", path: "") }
rejects { _ = try RcloneCommandPlan.arguments(profile: profile, operation: "icloud-tree-proof", path: "Folder") }
var treeCommands: [String] = []
let boundTree = try ICloudBackendTreeProof.resolve(profile: unrootedApple, path: "Grüsse", configurationIdentity: "binding") { arguments, limit in
    treeCommands.append(arguments[0])
    if arguments[0] == "backend" {
        require(arguments[1] == "opencommander-tree-proof" && Array(arguments.suffix(2)) == ["OpenCommander:", "Grüsse"] &&
                limit == ICloudBackendTreeProof.maximumOutput, "unexpected iCloud tree backend command")
        return correctTree
    }
    require(arguments.last == "OpenCommander:", "iCloud tree did not verify root in its parent directory")
    return try JSONSerialization.data(withJSONObject: [folderRow])
}
require(treeCommands == ["backend", "lsjson"] && boundTree.configurationIdentity == "binding" && boundTree.tree.entries == [nested, leaf],
        "bound tree proof lost root listing or configuration identity")
rejects {
    _ = try ICloudBackendTreeProof.resolve(profile: unrootedApple, path: "Grüsse", configurationIdentity: "binding") { arguments, _ in
        if arguments[0] == "backend" { return correctTree }
        var wrong = folderRow; wrong["ID"] = folderID + "#different-revision"
        return try JSONSerialization.data(withJSONObject: [wrong])
    }
}
print("PASS iCloud tree proof checks unique names, revisions, lineage, parent listing and configuration binding")
let accountRoot = try decodeICloudProof(["version": 1, "namespace": accountScope, "components": [String](),
    "itemID": ICloudBackendPathProof.rootID, "directory": true], path: "")
require(try accountRoot.storageRoot(configurationIdentity: "binding", entry: false).directoryProviderID == ICloudBackendPathProof.rootID,
        "iCloud account root did not preserve its known provider identity")
for change in [nil, "new-account", "new-revision"] as [String?] {
    var commands: [String] = []
    func resolveEntry() throws -> CloudStorageRoot {
        try ICloudBackendPathProof.resolve(profile: unicodeApple, path: decomposedName, configurationIdentity: "binding", entry: true) { arguments, limit in
            commands.append(arguments[0])
            if arguments[0] == "lsjson" {
                require(arguments.last == "OpenCommander:Grüsse" && limit == 32 * 1024 * 1024, "unexpected iCloud parent listing")
                return try JSONSerialization.data(withJSONObject: [row])
            }
            require(arguments.last == "Grüsse/Prüfung.txt" && limit == 64 * 1024, "unexpected iCloud proof arguments")
            var result = proofData
            if commands.count == 3 {
                if change == "new-account" { result["namespace"] = "icloud:" + String(repeating: "b", count: 64) }
                if change == "new-revision" { result["etag"] = "changed" }
            }
            return try JSONSerialization.data(withJSONObject: result)
        }
    }
    if change == nil { require(try resolveEntry() == provedRoot, "stable iCloud proof did not resolve") }
    else { rejects { _ = try resolveEntry() } }
    require(commands == ["backend", "lsjson", "backend"], "iCloud proof did not bracket the listing")
}
print("PASS iCloud storage proof decoder and CLI arguments reject unverified identity and cross-check file and directory listings")
let testArgumentHelper = ProcessInfo.processInfo.environment["OPENCOMMANDER_TEST_ARGUMENT_HELPER"].map { URL(fileURLWithPath: $0) }
let runner = RcloneProcessRunner(argumentHelper: testArgumentHelper)
require(testArgumentHelper != nil, "native argument helper not provided")
for spelling in ["Grüsse/Prüfung.txt", "Gru\u{308}sse/Pru\u{308}fung.txt", "--not-a-flag; $(echo nope)"] {
    let echoed = try runner.run(URL(fileURLWithPath: "/usr/bin/printf"), ["%s", spelling], id: UUID().uuidString)
    require(echoed == Data(spelling.utf8), "process changed literal UTF-8 arguments")
}
print("PASS native child argv preserves NFC, NFD and literal shell metacharacters byte-for-byte")
rejects { _ = try runner.run(URL(fileURLWithPath: "/usr/bin/printf"), ["%s", "a\u{0}b"], id: UUID().uuidString) }
let cleanEnvironment = try runner.run(URL(fileURLWithPath: "/usr/bin/env"), [], id: UUID().uuidString)
require(!String(decoding: cleanEnvironment, as: UTF8.self).contains("OPENCOMMANDER_CLOUD_ARGV"), "argument envelope leaked into provider environment")
print("PASS native argument helper refuses embedded NUL and strips its envelope before exec")
do {
    let command = URL(fileURLWithPath: "/bin/sh")
    let script = "printf '%s\\n' \"$1\" >&2; exit 1"
    let cases = [
        ("HTTP 503: serviceNotAvailable", "cloud_temporarily_unavailable", true),
        ("connection reset", "cloud_temporarily_unavailable", true),
        ("unexpected result SYNTHETIC_SECRET", "cloud_request_failed", true),
        ("HTTP 401: unauthorized", "cloud_session_expired", false),
        ("HTTP 429: too many requests", "cloud_rate_limited", false),
    ]
    for (diagnostic, key, uncertain) in cases {
        let id = UUID().uuidString
        var launched = false
        do {
            _ = try runner.run(command, ["-c", script, "fixture", diagnostic], id: id, didLaunch: { launched = true })
            fatalError("failing share helper was reported as successful")
        } catch {
            let result = CloudProviderErrors.sharingFailure(error, afterLaunch: launched)
            require(launched && result.localizedDescription == key, "share failure lost its diagnostic category")
            require((result.userInfo[CloudProviderErrors.sharingMayRemainKey] as? Bool == true) == uncertain,
                    "share failure lost or invented an uncertain publication outcome")
            require(!String(describing: result.userInfo).contains("SYNTHETIC_SECRET"), "share failure exposed raw provider diagnostics")
        }
    }
    let cancelled = UUID().uuidString
    runner.cancel(cancelled)
    defer { runner.finish(cancelled) }
    var launched = false
    do {
        _ = try runner.run(command, ["-c", "exit 0"], id: cancelled, didLaunch: { launched = true })
        fatalError("an already cancelled link command ran")
    } catch {
        require(!launched && CloudProviderErrors.sharingFailure(error, afterLaunch: launched)
            .userInfo[CloudProviderErrors.sharingMayRemainKey] == nil, "pre-launch failure was marked as provider mutation")
    }
    do {
        _ = try runner.run(URL(fileURLWithPath: "/bin/sleep"), ["1"], id: UUID().uuidString, timeout: 0.1,
                           didLaunch: { launched = true })
        fatalError("timed-out link command returned a result")
    } catch {
        let result = CloudProviderErrors.sharingFailure(error, afterLaunch: launched)
        require(launched && result.localizedDescription == "cloud_timeout" &&
                result.userInfo[CloudProviderErrors.sharingMayRemainKey] as? Bool == true,
                "native process timeout lost the uncertain sharing outcome")
    }
    print("PASS rclone link subprocess: timeout and uncertain receipts are marked; explicit refusal and pre-launch cancellation are distinguished")
}
let binaryRoot = FileManager.default.temporaryDirectory.appendingPathComponent("OpenCommander-RuntimeCache-" + UUID().uuidString)
try FileManager.default.createDirectory(at: binaryRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
defer { try? FileManager.default.removeItem(at: binaryRoot) }
let binaryFixture = binaryRoot.appendingPathComponent("rclone")
let markerFixture = binaryRoot.appendingPathComponent("binary-sha256.txt")
try Data("synthetic executable A".utf8).write(to: binaryFixture)
require(chmod(binaryFixture.path, 0o700) == 0, "executable fixture mode")
let initialDigest = try RcloneRuntime.hash(binaryFixture)
try Data(initialDigest.utf8).write(to: markerFixture)
let cachedRuntime = RcloneRuntime(root: binaryRoot, runner: runner)
let helperFixture = binaryRoot.appendingPathComponent(RcloneRuntime.iCloudExecutableName)
var signatureChecks = 0
func inspectICloudHelper(_ url: URL) throws {
    require(url == helperFixture, "wrong bundled iCloud path")
    signatureChecks += 1
}
require(try RcloneRuntime.bundledICloudExecutable(in: binaryRoot, required: false, verify: inspectICloudHelper) == nil,
        "older builds should retain ordinary iCloud access")
rejects { _ = try RcloneRuntime.bundledICloudExecutable(in: binaryRoot, required: true, verify: inspectICloudHelper) }
try FileManager.default.createSymbolicLink(at: helperFixture, withDestinationURL: binaryFixture)
rejects { _ = try RcloneRuntime.bundledICloudExecutable(in: binaryRoot, required: false, verify: inspectICloudHelper) }
try FileManager.default.removeItem(at: helperFixture)
try FileManager.default.linkItem(at: binaryFixture, to: helperFixture)
rejects { _ = try RcloneRuntime.bundledICloudExecutable(in: binaryRoot, required: true, verify: inspectICloudHelper) }
try FileManager.default.removeItem(at: helperFixture)
try FileManager.default.copyItem(at: binaryFixture, to: helperFixture)
require(chmod(helperFixture.path, 0o722) == 0, "writable helper fixture mode")
rejects { _ = try RcloneRuntime.bundledICloudExecutable(in: binaryRoot, required: false, verify: inspectICloudHelper) }
require(signatureChecks == 0, "unsafe helper reached signature verification")
require(chmod(helperFixture.path, 0o755) == 0, "valid helper fixture mode")
rejects {
    _ = try RcloneRuntime.bundledICloudExecutable(in: binaryRoot, required: false) { _ in
        throw CloudConnection.failure("cloud_runtime_unsafe")
    }
}
require(try RcloneRuntime.bundledICloudExecutable(in: binaryRoot, required: true, verify: inspectICloudHelper) == helperFixture &&
        signatureChecks == 1, "accepted helper did not pass the signature gate")
try FileManager.default.removeItem(at: helperFixture)
print("PASS bundled iCloud runtime refuses unsafe paths and signature failures; proof never falls back to stock runtime")
for _ in 0..<20 { _ = try cachedRuntime.executable(id: "cache-proof") }
require(cachedRuntime.binaryVerificationCount == 1, "unchanged binary rehashed for every request")
let nextRequestRuntime = RcloneRuntime(root: binaryRoot, runner: runner)
_ = try nextRequestRuntime.executable(id: "next-request-proof")
require(nextRequestRuntime.binaryVerificationCount == 0, "bridge request discarded process-local binary proof")
let originalDate = try FileManager.default.attributesOfItem(atPath: binaryFixture.path)[.modificationDate] as! Date
try Data("synthetic executable B".utf8).write(to: binaryFixture)
try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: binaryFixture.path)
rejects { _ = try cachedRuntime.executable(id: "modified-proof") }
try Data("synthetic executable A".utf8).write(to: binaryFixture)
_ = try cachedRuntime.executable(id: "restored-proof")
try Data(String(repeating: "0", count: 64).utf8).write(to: markerFixture)
rejects { _ = try cachedRuntime.executable(id: "marker-proof") }
try Data(initialDigest.utf8).write(to: markerFixture)
let alternateMarker = binaryRoot.appendingPathComponent("other-digest.txt")
try Data(initialDigest.utf8).write(to: alternateMarker)
try FileManager.default.removeItem(at: markerFixture)
try FileManager.default.createSymbolicLink(at: markerFixture, withDestinationURL: alternateMarker)
rejects { _ = try cachedRuntime.executable(id: "marker-symlink-proof") }
try FileManager.default.removeItem(at: markerFixture)
require(mkfifo(markerFixture.path, 0o600) == 0, "marker FIFO fixture")
rejects { _ = try cachedRuntime.executable(id: "marker-fifo-proof") }
rejects { _ = try RcloneRuntime.hash(markerFixture) }
try FileManager.default.removeItem(at: markerFixture)
try Data(repeating: 48, count: 65).write(to: markerFixture)
rejects { _ = try cachedRuntime.executable(id: "oversized-marker-proof") }
try Data(initialDigest.utf8).write(to: markerFixture)
require(chmod(markerFixture.path, 0o622) == 0, "unsafe marker fixture mode")
rejects { _ = try cachedRuntime.executable(id: "marker-mode-proof") }
require(chmod(markerFixture.path, 0o600) == 0, "restore marker fixture mode")
_ = try cachedRuntime.executable(id: "valid-marker-proof")
print("PASS runtime checksum marker rejects symlinks, FIFO, oversized data and writable modes before using cached executable")
require(chmod(binaryFixture.path, 0o722) == 0, "unsafe fixture mode")
rejects { _ = try cachedRuntime.executable(id: "mode-proof") }
require(chmod(binaryFixture.path, 0o700) == 0, "restore fixture mode")
try FileManager.default.removeItem(at: binaryFixture)
try FileManager.default.createSymbolicLink(at: binaryFixture, withDestinationURL: URL(fileURLWithPath: "/bin/echo"))
rejects { _ = try cachedRuntime.executable(id: "symlink-proof") }
print("PASS runtime digest reused for unchanged executable; writes with restored mtime, marker tampering, unsafe modes and symlinks invalidate/refuse cache")
do {
    let root = binaryRoot.appendingPathComponent("unsafe-lease", isDirectory: true)
    let fm = FileManager.default
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    let lock = root.appendingPathComponent("install.lock")
    let unrelated = binaryRoot.appendingPathComponent("unrelated-lease")
    try Data("owned sentinel".utf8).write(to: unrelated)
    let runtime = RcloneRuntime(root: root, runner: runner)
    runtime.fetchFixture = { _, _ in fatalError("Unsafe installation lease reached download") }
    try fm.createSymbolicLink(at: lock, withDestinationURL: unrelated)
    rejects { _ = try runtime.executable(id: "symlink-lease") }
    try fm.removeItem(at: lock)
    try fm.linkItem(at: unrelated, to: lock)
    rejects { _ = try runtime.executable(id: "hardlink-lease") }
    try fm.removeItem(at: lock)
    require(mkfifo(lock.path, 0o600) == 0, "Cannot seed FIFO lease")
    rejects { _ = try runtime.executable(id: "fifo-lease") }
    require(try Data(contentsOf: unrelated) == Data("owned sentinel".utf8), "Unsafe lease changed the unrelated file")
    print("PASS installation lease rejects symlink, hard link and FIFO before any runtime download")
}
for interrupted in [false, true] {
    let root = binaryRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let runtime = RcloneRuntime(root: root, runner: runner)
    var phases: [String] = []
    var requests: [URL] = []
    runtime.status = { phases.append($0) }
#if arch(arm64)
    let architecture = "arm64"
#else
    let architecture = "amd64"
#endif
    let release = "v1.75.2"
    let archive = "rclone-\(release)-osx-\(architecture).zip"
    runtime.fetchFixture = { url, destination in
        requests.append(url)
        switch url.lastPathComponent {
        case "version.txt": try Data("rclone \(release)\n".utf8).write(to: destination)
        case "SHA256SUMS":
            let digest = String(repeating: "0", count: 64)
            try Data("\(digest)  \(archive)\n".utf8).write(to: destination)
        case archive:
            try Data("unverified archive bytes".utf8).write(to: destination)
            if interrupted { throw URLError(.networkConnectionLost) }
        default: fatalError("Unexpected runtime fetch")
        }
    }
    do {
        _ = try runtime.executable(id: "fixture-install")
        fatalError("Failed runtime download was installed")
    } catch {
        if interrupted {
            require((error as? URLError)?.code == .networkConnectionLost, "download failure lost")
        } else {
            require(error.localizedDescription == "cloud_runtime_unsafe", "checksum refusal missing")
        }
    }
    require(requests.map(\.absoluteString) == [
        "https://downloads.rclone.org/version.txt",
        "https://downloads.rclone.org/\(release)/SHA256SUMS",
        "https://downloads.rclone.org/\(release)/\(archive)"
    ], "runtime fetched a nonofficial or unexpected URL")
    let expected = ["cloud_runtime_metadata", "cloud_runtime_download"] + (interrupted ? [] : ["cloud_runtime_verify"])
    require(phases == expected, "failed runtime reached extraction or skipped a phase")
    require(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["install.lock"], "failed install left executable, marker or staging files")
    print(interrupted ? "PASS interrupted runtime download cleans staging before extraction" : "PASS runtime ZIP checksum mismatch stops before extraction and publication")
}
func canBindAuthorizationPort(_ port: UInt16) -> Bool {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    guard descriptor >= 0 else { return false }
    defer { close(descriptor) }
    var local = sockaddr_in()
    local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    local.sin_family = sa_family_t(AF_INET)
    local.sin_port = port.bigEndian
    local.sin_addr.s_addr = inet_addr("127.0.0.1")
    return withUnsafePointer(to: &local) { value in
        value.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
    }
}
let closingRunner = RcloneProcessRunner(argumentHelper: testArgumentHelper)
let listenerReady = URL(fileURLWithPath: "/private/tmp/OpenCommander-OAuthExit-" + UUID().uuidString)
defer { try? FileManager.default.removeItem(at: listenerReady) }
let listenerStopped = DispatchSemaphore(value: 0)
DispatchQueue.global().async {
    defer { listenerStopped.signal() }
    do {
        _ = try closingRunner.run(URL(fileURLWithPath: "/usr/bin/python3"),
            ["-c", "import socket,sys,time; s=socket.socket(); s.bind(('127.0.0.1',0)); s.listen(); open(sys.argv[1],'w').write(str(s.getsockname()[1])); time.sleep(60)", listenerReady.path],
            id: "pending-oauth", timeout: 60, browser: { _ in }, setupKind: "drive")
        fatalError("authorization listener survived host shutdown")
    } catch { require(error is CancellationError, "host shutdown did not cancel its pending operation") }
}
let readyDeadline = Date().addingTimeInterval(10)
// Creation precedes the child's write: an existing, still-empty file is not
// proof that the listener has published its port yet.
var publishedPort: UInt16?
while Date() < readyDeadline {
    if let value = try? String(contentsOf: listenerReady, encoding: .utf8),
       let candidate = UInt16(value), candidate > 0 {
        publishedPort = candidate
        break
    }
    Thread.sleep(forTimeInterval: 0.01)
}
guard let port = publishedPort else {
    closingRunner.shutdown()
    fatalError("authorization listener did not publish a valid port within 10 seconds")
}
closingRunner.shutdown()
require(listenerStopped.wait(timeout: .now() + 5) == .success, "authorization listener remained alive")
require(canBindAuthorizationPort(port), "shutdown did not release the authorization port")
closingRunner.finish("pending-oauth")
rejects { _ = try closingRunner.run(URL(fileURLWithPath: "/usr/bin/printf"), ["unexpected"], id: "later") }
print("PASS host shutdown stops pending authorization listener, frees its port and rejects new subprocesses")
let abruptMarker = URL(fileURLWithPath: "/private/tmp/OpenCommander-AuthHostFixture-" + UUID().uuidString)
defer { try? FileManager.default.removeItem(at: abruptMarker) }
let fixtureHost = Process()
fixtureHost.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
fixtureHost.arguments = ["--authorization-host-fixture", abruptMarker.path]
try fixtureHost.run()
defer { if fixtureHost.isRunning { _ = kill(fixtureHost.processIdentifier, SIGKILL); fixtureHost.waitUntilExit() } }
let abruptReady = DispatchTime.now() + 5
var abruptPort: UInt16?
while fixtureHost.isRunning && DispatchTime.now() < abruptReady {
    if let text = try? String(contentsOf: abruptMarker, encoding: .utf8), let value = UInt16(text), value != 0 {
        abruptPort = value
        break
    }
    Thread.sleep(forTimeInterval: 0.01)
}
guard let abruptPort else { fatalError("abrupt host fixture failed before listening") }
require(fixtureHost.isRunning && kill(fixtureHost.processIdentifier, SIGKILL) == 0, "could not stop owned fixture host")
fixtureHost.waitUntilExit()
let abruptReleased = DispatchTime.now() + 3
while !canBindAuthorizationPort(abruptPort) && DispatchTime.now() < abruptReleased {
    Thread.sleep(forTimeInterval: 0.01)
}
require(canBindAuthorizationPort(abruptPort), "OAuth listener outlived an abruptly terminated host")
print("PASS abrupt host termination releases its authorization port even when the backend ignores SIGTERM")
let output = try runner.run(URL(fileURLWithPath: "/usr/bin/printf"), ["%s", "a b;$(no shell)"], id: "literal")
require(String(decoding: output, as: UTF8.self) == "a b;$(no shell)", "shell interpretation")
rejects { _ = try runner.run(URL(fileURLWithPath: "/usr/bin/yes"), [], id: "limit", maximumOutput: 4096) }
let deadlineStart = DispatchTime.now().uptimeNanoseconds
do {
    _ = try runner.run(URL(fileURLWithPath: "/bin/sleep"), ["10"], id: "timeout", timeout: 0.2)
    fatalError("child exceeded its timeout without an error")
} catch {
    require((error as NSError).localizedDescription == "cloud_timeout", "timeout lost its retryable classification")
}
require(DispatchTime.now().uptimeNanoseconds - deadlineStart < 3_000_000_000, "timeout did not stop the actual child promptly")
let invalidTimeoutMarker = binaryRoot.appendingPathComponent("invalid-timeout-started")
for (index, value) in ([TimeInterval(0), -1, .infinity, .nan, 86401]).enumerated() {
    rejects { _ = try runner.run(URL(fileURLWithPath: "/usr/bin/touch"), [invalidTimeoutMarker.path],
                                id: "invalid-timeout-\(index)", timeout: value) }
    require(!FileManager.default.fileExists(atPath: invalidTimeoutMarker.path), "invalid timeout launched a mutating child")
}
_ = try runner.run(URL(fileURLWithPath: "/bin/sleep"), ["0.2"], id: "short-success", timeout: 2)
print("PASS monotonic process deadlines: actual timeout classification/bound, normal completion, invalid budgets launch no child")
runner.cancel("before-start")
rejects { _ = try runner.run(URL(fileURLWithPath: "/bin/sleep"), ["10"], id: "before-start") }
runner.finish("before-start")
print("PASS native runner: no shell, bounded output, timeout and pre-start cancellation")
let stalledID = "cancel-stalled-worker"
let stalledStart = DispatchTime.now()
do {
    _ = try runner.run(URL(fileURLWithPath: "/bin/sh"), ["-c", "kill -STOP $$"],
                       id: stalledID, timeout: 9, didLaunch: {
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { runner.cancel(stalledID) }
    })
    fatalError("Stopped worker was reported as a successful transfer")
} catch {
    require(error is CancellationError, "Stopped worker did not report cancellation")
}
runner.finish(stalledID)
require(DispatchTime.now().uptimeNanoseconds - stalledStart.uptimeNanoseconds < 5_000_000_000,
        "Cancelling a stopped helper waited for the transfer deadline")
print("PASS cancelling a stalled owned helper stops it before the transfer deadline")
let browserStart = Date()
let browserDelivered = DispatchSemaphore(value: 0)
_ = try runner.run(URL(fileURLWithPath: "/usr/bin/python3"),
    ["-c", "import sys,time; sys.stderr.write('http://127.0.0.1:53682/auth?state=abcdefghijklmnopqrstuv\\n'); sys.stderr.flush(); time.sleep(3)"],
    id: "live-browser-url", timeout: 5, browser: { url in
        require(Date().timeIntervalSince(browserStart) < 2, "browser URL buffered until process exit")
        require(url.host == "127.0.0.1", "unexpected browser host")
        browserDelivered.signal()
    })
require(browserDelivered.wait(timeout: .now()) == .success, "browser callback never delivered")
print("PASS short OAuth browser URL delivered while child process is still waiting")
let quotaError = CloudProviderErrors.classify(Data("SYNTHETIC_SECRET_TOKEN: defaultPerMinutePerProject".utf8))
require(CloudProviderErrors.cooldown(quotaError) == 60 && quotaError.localizedDescription == "cloud_google_quota", "Google application quota classification/cooldown")
require(!quotaError.localizedDescription.contains("SYNTHETIC"), "provider error leaked credential output")
let iCloudStorageQuota = CloudProviderErrors.classify(Data(#"""
    ERROR : Video-over.mp4: Failed to copy: HTTP error 413 (413 Request Entity Too Large) returned body: "{
      "uuid": "SYNTHETIC_PRIVATE_DETAIL",
      "messageForDeveloper": "Quota exceeded",
      "error_code": "QUOTA_EXCEEDED",
      "retryAfter": 335,
      "serverErrorCode": "QUOTA_EXCEEDED",
      "reason": "Quota exceeded"
    }"
    """#.utf8))
require(iCloudStorageQuota.domain == NSPOSIXErrorDomain && iCloudStorageQuota.code == Int(EDQUOT) &&
        CloudProviderErrors.cooldown(iCloudStorageQuota) == nil &&
        !iCloudStorageQuota.localizedDescription.contains("SYNTHETIC"),
        "iCloud's storage quota response must ask for free space and suppress request retry and raw output")
let payloadTooLarge = CloudProviderErrors.classify(Data("HTTP error 413 (413 Request Entity Too Large)".utf8))
require(payloadTooLarge.localizedDescription == "cloud_request_failed", "An unrelated 413 must not become a storage quota failure")
let quotedICloudStorageQuota = CloudProviderErrors.classify(Data(#"Failed to copy: HTTP error 413 (413 Request Entity Too Large) returned body: "{\n  \"error_code\" : \"QUOTA_EXCEEDED\",\n  \"reason\" : \"Quota exceeded\"\n}""#.utf8))
require(quotedICloudStorageQuota.domain == NSPOSIXErrorDomain && quotedICloudStorageQuota.code == Int(EDQUOT) &&
        CloudProviderErrors.cooldown(quotedICloudStorageQuota) == nil,
        "The bundled runtime's escaped Apple response must also report insufficient storage")
let requestQuota = CloudProviderErrors.classify(Data(#"HTTP error 429 returned body: {"error_code":"QUOTA_EXCEEDED"}"#.utf8))
require(CloudProviderErrors.cooldown(requestQuota) != nil, "Request quotas must retain retry cooldown")
print("PASS iCloud storage quotas differ from request quotas and unrelated payload limits")
require(CloudProviderErrors.cooldown(CloudProviderErrors.classify(Data("invalid_grant SYNTHETIC_SECRET".utf8))) == nil, "authentication retried")
require(CloudProviderErrors.cooldown(CloudProviderErrors.classify(Data("defaultPerMinutePerProject invalid_grant".utf8))) == nil, "quota hides authentication denial")
for port in [40123, 42917] {
    let diagnostic = "dial tcp 127.0.0.1:\(port): connect: connection refused"
    let failure = CloudProviderErrors.classify(Data(diagnostic.utf8))
    require(failure.localizedDescription == "cloud_temporarily_unavailable" &&
            CloudProviderErrors.cooldown(failure) == 10, "network endpoint misread as HTTP status")
    require(!failure.localizedDescription.contains("127.0.0.1"), "provider diagnostic exposed endpoint")
}
for diagnostic in [
    #"ERROR : error listing: Post "https://api.dropboxapi.com/2/files/list_folder": EOF"#,
    #"Failed to lsjson: Get "https://www.googleapis.com/drive/v3/files": unexpected EOF"#,
] {
    let failure = CloudProviderErrors.classify(Data(diagnostic.utf8))
    require(failure.localizedDescription == "cloud_temporarily_unavailable" &&
            CloudProviderErrors.cooldown(failure) == 10, "abrupt HTTP transport close was not retryable")
    require(!failure.localizedDescription.contains("https://"), "provider error exposed the request URL")
}
for diagnostic in ["Could not stat folder EOF: not found", #"Get "fixture:EOF": unexpected EOF"#] {
    let failure = CloudProviderErrors.classify(Data(diagnostic.utf8))
    require(failure.localizedDescription == "cloud_request_failed" &&
            CloudProviderErrors.cooldown(failure) == nil, "an ordinary path was mistaken for a transport close")
}
print("PASS HTTP transport EOF is retryable without treating EOF in a path as a network failure")
for diagnostic in ["HTTP/1.1 401", "googleapi: Error 401:", #"{"status_code":401}"#] {
    require(CloudProviderErrors.classify(Data(diagnostic.utf8)).localizedDescription == "cloud_login_incomplete",
            "actual HTTP authorization failure missed")
}
let rejectedAppleSession = "validateSession failed: HTTP error 421 (421 Misdirected Request)"
let rejectedAppleSessionBytes = Data(rejectedAppleSession.utf8)
require(CloudProviderErrors.classify(rejectedAppleSessionBytes).localizedDescription == "cloud_icloud_verification",
        "an Apple session-validation refusal must request verification when the response has no diagnostic body")
require(CloudSetupQuestion.loginFailure(kind: "iclouddrive", detail: rejectedAppleSession).localizedDescription == "cloud_icloud_verification",
        "the setup wizard must direct the user to Apple verification")
let expiredAppleDriveSession = #"error listing: HTTP error 421 (421 Misdirected Request) returned body: "{\"reason\":\"Invalid global session\",\"error\":2,\"detail\":\"SYNTHETIC_PRIVATE_DETAIL\"}""#
let expiredAppleDriveFailure = CloudProviderErrors.classify(Data(expiredAppleDriveSession.utf8))
require(expiredAppleDriveFailure.localizedDescription == "cloud_icloud_verification" &&
        CloudSetupQuestion.requiresNewLogin(kind: "iclouddrive", error: expiredAppleDriveFailure) &&
        CloudProviderErrors.cooldown(expiredAppleDriveFailure) == nil,
        "An expired Apple Drive session must offer sign-in after a listing failure")
require(CloudSetupQuestion.loginFailure(kind: "iclouddrive", detail: expiredAppleDriveSession)
    .localizedDescription == "cloud_icloud_verification", "Apple Drive setup must preserve the verification action")
require(CloudProviderErrors.classify(Data(#"HTTP error 421 returned body: {"reason":"Unexpected host","detail":"Invalid global session"}"#.utf8))
    .localizedDescription == "cloud_request_failed", "Unrelated 421 responses must not trigger Apple reauthentication")
require(CloudProviderErrors.classify(Data("request failed: HTTP error 421 (421 Misdirected Request)".utf8))
    .localizedDescription == "cloud_request_failed", "a generic 421 must not be treated as an Apple account error")
print("PASS Apple's HTTP 421 session-validation refusal requests verification without reclassifying generic 421 responses")
for diagnostic in ["Failed to lsjson: invalid_access_token/...", #"{"error":{".tag":"expired_access_token"}}"#,
                   #"{"error_summary":"invalid_access_token/...","debug":"SYNTHETIC_SECRET"}"#] {
    let failure = CloudProviderErrors.classify(Data(diagnostic.utf8))
    require(failure.localizedDescription == "cloud_login_incomplete" && CloudProviderErrors.cooldown(failure) == nil,
            "Dropbox authentication diagnostic without a status code missed")
}
require(CloudProviderErrors.classify(Data("Could not stat folder invalid_access_token/Archive: not found".utf8))
    .localizedDescription == "cloud_request_failed", "A Dropbox path was mistaken for an authorization diagnostic")
print("PASS Dropbox authorization tags require sign-in without an HTTP status and an ordinary path is not a tag")
let authorizationContexts: [(String?, String)] = [
    (nil, "cloud_session_expired"), ("dropbox", "cloud_login_incomplete"),
]
for (setupKind, expected) in authorizationContexts {
    do {
        _ = try runner.run(URL(fileURLWithPath: "/bin/sh"),
            ["-c", "printf '%s\\n' 'Failed to lsjson: invalid_access_token/...' >&2; exit 1"],
            id: UUID().uuidString, setupKind: setupKind)
        fatalError("rejected token was accepted")
    } catch {
        require((error as NSError).localizedDescription == expected, "wrong recovery destination for a Dropbox token refusal")
    }
}
print("PASS a rejected saved session directs users to sign in again without changing setup validation")

for (diagnostic, isAccessOnly) in [
    ("googleapi: Error 401: Invalid Credentials", true),
    ("Failed to lsjson: invalid_access_token/...", true),
    (#"oauth2: cannot fetch token: 400 Bad Request Response: {"error":"invalid_grant"}"#, false),
    ("oauth2: invalid_grant", false),
] {
    let failure = CloudProviderErrors.savedSessionFailure(Data(diagnostic.utf8))
    require(CloudProviderErrors.rejectedAccessToken(failure) == isAccessOnly, "wrong credential recovery classification")
    require((CloudProviderErrors.cooldown(CloudProviderErrors.savedSessionRecovery(failure, renewable: true)) != nil) == isAccessOnly,
            "a saved renewable login must survive an access-only error")
    require(CloudProviderErrors.cooldown(CloudProviderErrors.savedSessionRecovery(failure, renewable: false)) == nil,
            "a legacy non-renewable session must still offer sign-in")
}
print("PASS runtime distinguishes a rejected access token from explicit revocation of a saved login")
let unauthorizedFilename = "ERROR : Unauthorized report.txt: Failed to copy: couldn't copy from /own/Unauthorized report.txt: errno -1"
let pathFailure = CloudProviderErrors.classify(Data(unauthorizedFilename.utf8))
require(pathFailure.localizedDescription == "cloud_request_failed", "an Unauthorized filename was mistaken for an account error")
let permissionFailure = CloudProviderErrors.classify(Data(
    #"ERROR : Unauthorized report.txt: Failed to copy: HTTP 403 {"error":{"code":"accessDenied"}}"#.utf8))
require(permissionFailure.domain == NSPOSIXErrorDomain && permissionFailure.code == Int(EACCES),
        "a filename masked a structured permission error")
let transientFailure = CloudProviderErrors.classify(Data(
    "ERROR : Unauthorized report.txt: Failed to copy: connection reset by peer".utf8))
require(CloudProviderErrors.cooldown(transientFailure) == 10, "a filename masked a temporary transport error")
for diagnostic in ["Unauthorized", "Failed to list: Unauthorized", #"{"error":{"message":"Unauthorized."}}"#] {
    require(CloudProviderErrors.classify(Data(diagnostic.utf8)).localizedDescription == "cloud_login_incomplete",
            "an actual unauthorized diagnostic must require sign-in")
}
print("PASS an Unauthorized filename does not mask a permission or network error, explicit authorization remains recognised")
for diagnostic in ["HTTP status 429", "googleapi: Error 429:", #"{"status_code":429}"#] {
    require(CloudProviderErrors.classify(Data(diagnostic.utf8)).localizedDescription == "cloud_rate_limited",
            "actual HTTP throttling missed")
}
print("PASS network endpoints remain retryable; actual HTTP authentication and throttling stay distinct")
do {
    _ = try runner.run(URL(fileURLWithPath: "/usr/bin/python3"), ["-c", "import sys; sys.stderr.write('SYNTHETIC_CREDENTIAL-' * 10000 + ' defaultPerMinutePerProject'); sys.exit(1)"], id: "bounded-error-output", timeout: 5)
    fatalError("failed subprocess accepted")
} catch {
    require(!(error as NSError).localizedDescription.contains("SYNTHETIC"), "stderr leaked in process failure")
}
do {
    _ = try runner.run(URL(fileURLWithPath: "/usr/bin/python3"), ["-c", "import sys; sys.stderr.write('defaultPerMinutePerProject SYNTHETIC_SECRET'); sys.exit(1)"], id: "quota-output", timeout: 5)
    fatalError("failed quota request accepted")
} catch { require(CloudProviderErrors.cooldown(error) == 60, "native runner did not classify quota stderr") }
print("PASS bounded stderr drain, sanitized provider errors, project-quota cooldown and no credential echo")
let identityFile = URL(fileURLWithPath: "/private/tmp/OpenCommander-ConfigIdentity-" + UUID().uuidString)
defer { try? FileManager.default.removeItem(at: identityFile) }
var identityProfile = profile; identityProfile.configPath = identityFile.path
try Data("[OpenCommander]\ntype = drive\ntoken = {\"access_token\":\"synthetic-account-a\"}\n".utf8).write(to: identityFile, options: .withoutOverwriting)
require(chmod(identityFile.path, 0o600) == 0, "private config fixture permissions")
let accountA = try CloudConfigurationValidator.identity(identityProfile)
try Data("[OpenCommander]\ntype = drive\ntoken = {\"access_token\":\"synthetic-account-b\"}\n".utf8).write(to: identityFile)
let accountB = try CloudConfigurationValidator.identity(identityProfile)
require(accountA != accountB && accountA.count == 64, "configuration changes keep cache identity")
require(chmod(identityFile.path, 0o644) == 0, "fixture mode change")
rejects { _ = try CloudConfigurationValidator.identity(identityProfile) }
print("PASS private bounded configuration identity, account/token change and world-readable-file refusal")
let appleQuestion = try CloudSetupQuestion.decode(Data(#"{"State":"*all-set,2,false","Option":{"Name":"password","IsPassword":true,"Required":true,"DefaultStr":"SYNTHETIC-OLD-PASSWORD"}}"#.utf8), kind: "iclouddrive")
require(appleQuestion.Option?.IsPassword == true && appleQuestion.automaticAnswer(kind: "iclouddrive") == nil, "password automatically submitted")
func setupQuestion(_ field: String, state: String, kind: String = "iclouddrive") throws -> CloudSetupQuestion {
    let payload = ["State": state, "Option": ["Name": field]] as [String: Any]
    return try CloudSetupQuestion.decode(JSONSerialization.data(withJSONObject: payload), kind: kind)
}
let unmarkedPassword = try setupQuestion("password", state: "login")
require(unmarkedPassword.isSensitiveAnswer && unmarkedPassword.obscuresPassword(kind: "iclouddrive"),
        "unmarked Apple password was not masked and protected in transport")
let appleID = try setupQuestion("apple_id", state: "login")
require(!appleID.isSensitiveAnswer && !appleID.obscuresPassword(kind: "iclouddrive"),
        "Apple account identifier was mistaken for the password")
for (field, state, expected) in [
    ("config_2fa", "2fa_do", true), ("config_2fa", "2fa_sms_1_sms", false),
    ("config_2fa_sms", "2fa_sms_1_sms", true), ("config_2fa_sms", "2fa_sms_20_voice", true),
    ("config_2fa_sms", "2fa_sms_select", false), ("config_2fa_sms", "2fa_sms_1_email", false),
    ("config_2fa_sms", "2fa_sms_1_sms\n", false), ("config_2fa_sms", "2fa_sms__sms", false),
    ("config_2fa_phone", "2fa_sms_1_sms", false), ("password", "2fa_do", false)
] {
    let question = try setupQuestion(field, state: state)
    require(question.supportsICloudSMS(kind: "iclouddrive") == expected &&
            !question.supportsICloudSMS(kind: "onedrive"), "SMS is available outside the approved iCloud code steps")
    if field.hasPrefix("config_2fa") {
        require(question.isSensitiveAnswer && !question.obscuresPassword(kind: "iclouddrive"),
                "verification input must be masked in the panel without password-obscuring its protocol value")
    }
}
print("PASS Apple password protection, masked verification input and exact iCloud SMS continuation states")
let phonePayload: [String: Any] = ["State": "2fa_sms_select", "Option": [
    "Name": "config_2fa_phone", "DefaultStr": "10_sms",
    "Examples": [["Value": "10_sms", "Help": "••01"], ["Value": "42_voice", "Help": "••02"]]
]]
let phoneQuestion = try CloudSetupQuestion.decode(JSONSerialization.data(withJSONObject: phonePayload), kind: "iclouddrive")
let phoneChoices = phoneQuestion.Option?.Examples ?? []
require(phoneQuestion.isICloudPhoneSelection(kind: "iclouddrive") &&
        phoneQuestion.initialChoiceValue(kind: "iclouddrive", choices: phoneChoices).isEmpty &&
        phoneQuestion.initialChoiceValue(kind: "drive", choices: phoneChoices) == "10_sms" &&
        !phoneQuestion.acceptsICloudPhoneSelection("") &&
        !phoneQuestion.acceptsICloudPhoneSelection("42_sms") &&
        phoneQuestion.acceptsICloudPhoneSelection("42_voice") &&
        phoneQuestion.automaticAnswer(kind: "iclouddrive") == nil,
        "iCloud must wait for an explicit selection and submit only the exact offered phone choice")
rejects { _ = try setupQuestion("config_2fa_phone", state: "2fa_sms_select") }
print("PASS iCloud trusted phone selection requires an explicit choice and preserves its provider value")
let smsQuestion = try setupQuestion("config_2fa_sms", state: "2fa_sms_42_sms")
let smsRetry = try CloudSetupQuestion.decode(Data(#"{"State":"2fa_sms_42_sms","Option":{"Name":"config_2fa_sms"},"Error":"Incorrect verification code"}"#.utf8), kind: "iclouddrive")
let differentNumber = try setupQuestion("config_2fa_sms", state: "2fa_sms_81_voice")
require(smsQuestion.startsICloudSMSCooldown(kind: "iclouddrive", replacing: unmarkedPassword) &&
        smsQuestion.startsICloudSMSCooldown(kind: "iclouddrive", replacing: phoneQuestion) &&
        differentNumber.startsICloudSMSCooldown(kind: "iclouddrive", replacing: smsQuestion) &&
        !smsRetry.startsICloudSMSCooldown(kind: "iclouddrive", replacing: smsQuestion) &&
        !smsQuestion.startsICloudSMSCooldown(kind: "iclouddrive", replacing: smsQuestion) &&
        !smsQuestion.startsICloudSMSCooldown(kind: "onedrive", replacing: phoneQuestion),
        "New Apple SMS challenges must start the cooldown without extending it after wrong code entry")
print("PASS iCloud SMS cooldown covers automatic delivery and phone selection without extending on a wrong code")
let retryInput = Data(#"{"State":"2fa_do","Option":{"Name":"config_2fa"},"Error":"SYNTHETIC_PROVIDER_DETAIL"}"#.utf8)
let retryQuestion = try CloudSetupQuestion.decode(retryInput, kind: "iclouddrive")
require(retryQuestion.hasRetryQuestion(kind: "iclouddrive") && !retryQuestion.complete &&
        retryQuestion.Error == "cloud_setup_answer_rejected" && retryQuestion.automaticAnswer(kind: "iclouddrive") == nil,
        "interactive Apple retry was lost, unredacted or automatically submitted")
rejects { _ = try CloudSetupQuestion.decode(retryInput, kind: "onedrive") }
rejects {
    _ = try CloudSetupQuestion.decode(Data(#"{"State":"2fa_sms_select","Option":{"Name":"config_2fa_sms"},"Error":"SYNTHETIC_PROVIDER_DETAIL"}"#.utf8), kind: "iclouddrive")
}
let trustRecheck = CloudSetupQuestion.loginFailure(kind: "iclouddrive", detail: "trust token expired, please reauth")
let webRecheck = CloudSetupQuestion.loginFailure(kind: "iclouddrive", detail: "requestPCS: missing pcs cookies")
let transientRecheck = CloudProviderErrors.temporary("cloud_timeout", cooldown: 25)
require(CloudSetupQuestion.requiresNewLogin(kind: "iclouddrive", error: trustRecheck) &&
        CloudSetupQuestion.requiresNewLogin(kind: "iclouddrive", error: webRecheck) &&
        !CloudSetupQuestion.requiresNewLogin(kind: "iclouddrive", error: transientRecheck) &&
        !CloudSetupQuestion.requiresNewLogin(kind: "drive", error: trustRecheck),
        "iCloud restart confused a terminal auth rejection with a retryable provider outage")
print("PASS Apple setup preserves only explicit retry questions and restarts expired trust or missing web approval")
let invalidGrant = CloudProviderErrors.classify(Data("oauth2: invalid_grant".utf8))
let expiredGoogleLogin = CloudSetupQuestion.loginFailure(kind: "drive", detail: "invalid_grant")
let sharedQuota = CloudProviderErrors.classify(Data("defaultPerMinutePerProject quota exceeded".utf8))
require(CloudSetupQuestion.requiresNewLogin(kind: "drive", error: expiredGoogleLogin) &&
        ["drive", "dropbox", "onedrive", "iclouddrive"].allSatisfy { kind in
            CloudSetupQuestion.requiresNewLogin(kind: kind, error: invalidGrant) &&
            !CloudSetupQuestion.requiresNewLogin(kind: kind, error: sharedQuota) &&
            !CloudSetupQuestion.requiresNewLogin(kind: kind, error: transientRecheck)
        }, "Setup must discard rejected login drafts but preserve authorization after quota or network errors")
print("PASS setup restarts expired authorization and keeps the same authorization for quota and transport retries")
for (detail, expected, cooldown) in [
    ("trust token expired, please reauth SYNTHETIC_PRIVATE_DETAIL", "cloud_icloud_verification", nil as TimeInterval?),
    ("requestPCS: missing pcs cookies SYNTHETIC_PRIVATE_DETAIL", "cloud_icloud_web_access", nil),
    ("requestPCS: timed out waiting for device approval SYNTHETIC_PRIVATE_DETAIL", "cloud_icloud_web_access", nil),
    ("HTTP status 429 Too Many Requests SYNTHETIC_PRIVATE_DETAIL", "cloud_rate_limited", 10),
    ("HTTP status 503 Service Unavailable SYNTHETIC_PRIVATE_DETAIL", "cloud_temporarily_unavailable", 10)
] {
    let continuation: [String: Any] = ["State": "2fa_do", "Option": ["Name": "config_2fa"], "Error": detail]
    let payload = try JSONSerialization.data(withJSONObject: continuation)
    do {
        _ = try CloudSetupQuestion.decode(payload, kind: "iclouddrive")
        fatalError("Apple account or provider error was mistaken for a rejected code")
    } catch {
        let failure = error as NSError
        require(failure.localizedDescription == expected && CloudProviderErrors.cooldown(failure) == cooldown,
                "Apple code question hid the account recovery or provider cooldown")
    }
}
for (field, state) in [("config_2fa", "2fa_do"), ("config_2fa_sms", "2fa_sms_1_sms")] {
    let continuation: [String: Any] = ["State": state, "Option": ["Name": field],
                                       "Error": "Incorrect verification code SYNTHETIC_PRIVATE_DETAIL"]
    let payload = try JSONSerialization.data(withJSONObject: continuation)
    let question = try CloudSetupQuestion.decode(payload, kind: "iclouddrive")
    require(question.State == state && question.Option?.Name == field &&
            question.Error == "cloud_setup_answer_rejected" && question.automaticAnswer(kind: "iclouddrive") == nil,
            "A wrong verification code must leave the same question open for a manual retry")
}
print("PASS iCloud code questions preserve terminal account recovery and temporary provider cooldown")
let codeErrorScript = "printf '%s' \"$RCLONE_TEST_ERROR\" >&2; exit 1"
for (state, endpoint, field) in [
    ("2fa_do", "validate2FACode failed:", "config_2fa"),
    ("2fa_sms_42_sms", "validateSMSCode:", "config_2fa_sms")
] {
    let payload = try runner.run(URL(fileURLWithPath: "/bin/sh"), ["-c", codeErrorScript],
        id: UUID().uuidString, environment: ["RCLONE_STATE": state,
            "RCLONE_TEST_ERROR": "CRITICAL: Failed to configure: \(endpoint) HTTP error 400 (400 Bad Request) returned body: SYNTHETIC_PRIVATE_DETAIL"],
        setupKind: "iclouddrive")
    let retry = try CloudSetupQuestion.decode(payload, kind: "iclouddrive")
    require(retry.State == state && retry.Option?.Name == field && retry.isSensitiveAnswer &&
            retry.Error == "cloud_setup_answer_rejected" && !String(decoding: payload, as: UTF8.self).contains("SYNTHETIC_PRIVATE_DETAIL"),
            "A live helper's nonzero code rejection must preserve the exact challenge and redact stderr")
}
for (state, detail) in [
    ("2fa_do", "validate2FACode failed: HTTP error 401 (401 Unauthorized) returned body: invalid session"),
    ("2fa_do", "validate2FACode failed: HTTP error 409 (409 Conflict)"),
    ("2fa_do", "validate2FACode failed: HTTP error 429 (429 Too Many Requests)"),
    ("2fa_do", "trustSession failed: HTTP error 401 (401 Unauthorized)"),
    ("2fa_do", "validateSMSCode: HTTP error 400 (400 Bad Request)"),
    ("authenticate", "validate2FACode failed: HTTP error 400 (400 Bad Request)")
] {
    do {
        _ = try runner.run(URL(fileURLWithPath: "/bin/sh"), ["-c", codeErrorScript], id: UUID().uuidString,
            environment: ["RCLONE_STATE": state, "RCLONE_TEST_ERROR": detail], setupKind: "iclouddrive")
        fatalError("An unrelated provider failure was turned into a code retry")
    } catch {
        let expected = CloudSetupQuestion.loginFailure(kind: "iclouddrive", detail: detail)
        require((error as NSError).localizedDescription == expected.localizedDescription,
                "Non-code failures must use the existing recovery action")
    }
}
print("PASS nonzero iCloud helper code failures preserve the challenge without applying to session, trust or rate failures")
let teamQuestion = try CloudSetupQuestion.decode(Data(#"{"State":"drive","Option":{"Name":"config_change_team_drive"}}"#.utf8), kind: "drive")
require(teamQuestion.automaticAnswer(kind: "drive") == "false", "personal Google Drive left incomplete")
let authQuestion = try CloudSetupQuestion.decode(Data(#"{"State":"oauth","Option":{"Name":"config_is_local"}}"#.utf8), kind: "dropbox")
require(authQuestion.automaticAnswer(kind: "dropbox") == "true", "browser login replaced by token-paste question")
rejects { _ = try CloudSetupQuestion.decode(Data(#"{"State":"broken"}"#.utf8), kind: "drive") }
rejects { _ = try CloudSetupQuestion.decode(Data(#"{"State":"broken","Option":{"Name":"--bad-option"}}"#.utf8), kind: "drive") }
rejects { _ = try CloudSetupQuestion.decode(Data(#"{"Error":"401 SYNTHETIC-SECRET"}"#.utf8), kind: "iclouddrive") }
require(CloudSetupQuestion.loginFailure(kind: "iclouddrive", detail: "requestPCS: SYNTHETIC-SECRET").localizedDescription == "cloud_icloud_web_access", "Apple web approval error not sanitized")
for detail in ["Your Apple ID or password was incorrect. SYNTHETIC_SECRET", "Incorrect password SYNTHETIC_SECRET", "ErrorCode: -20101 SYNTHETIC_SECRET", "invalid username/password combination SYNTHETIC_SECRET"] {
    let failure = CloudSetupQuestion.loginFailure(kind: "iclouddrive", detail: detail)
    require(failure.localizedDescription == "cloud_icloud_credentials_incorrect", "incorrect Apple credentials not classified")
    require(!failure.localizedDescription.contains("SYNTHETIC_SECRET"), "credential detail leaked")
    let retry = try JSONSerialization.data(withJSONObject: [
        "State": "*all-set,2,false", "Option": ["Name": "password"], "Error": detail
    ])
    do {
        _ = try CloudSetupQuestion.decode(retry, kind: "iclouddrive")
        require(false, "explicit incorrect Apple credentials downgraded to a generic retry")
    } catch let error as NSError {
        require(error.localizedDescription == "cloud_icloud_credentials_incorrect" &&
                CloudSetupQuestion.requiresNewLogin(kind: "iclouddrive", error: error),
                "an Apple password retry must surface the specific error and restart sign-in")
    }
}
print("PASS Apple credential rejection remains specific even with an interactive password question")
require(CloudSetupQuestion.loginFailure(kind: "iclouddrive", detail: "Device verification required; password field available").localizedDescription == "cloud_icloud_verification", "device verification misreported as wrong password")
require(CloudSetupQuestion.loginFailure(kind: "iclouddrive", detail: "Authentication failed SYNTHETIC_SECRET").localizedDescription == "cloud_icloud_signin_failed", "unknown Apple sign-in error falsely claims missing device verification")
require(CloudSetupQuestion.loginFailure(kind: "iclouddrive", detail: "HTTP 401 SYNTHETIC_SECRET").localizedDescription == "cloud_icloud_login_denied", "Apple rejection not classified")
for (detail, expected) in [
    ("validate2FACode failed: HTTP 401 SYNTHETIC_SECRET", "cloud_icloud_verification"),
    ("validate2FACode failed: HTTP 409 SYNTHETIC_SECRET", "cloud_icloud_verification"),
    ("trust token expired, please reauth SYNTHETIC_SECRET", "cloud_icloud_verification"),
    ("requestPCS(iclouddrive): HTTP error 500: Missing X-APPLE-WEBAUTH-TOKEN cookie SYNTHETIC_SECRET", "cloud_icloud_web_access"),
    ("requestPCS: HTTP error 500: Missing X-APPLE-WEBAUTH-TOKEN cookie SYNTHETIC_SECRET", "cloud_icloud_web_access"),
    ("requestPCS(iclouddrive): timed out waiting for device approval SYNTHETIC_SECRET", "cloud_icloud_web_access"),
    ("requestPCS: timed out waiting for device approval SYNTHETIC_SECRET", "cloud_icloud_web_access"),
    ("requestPCS(iclouddrive): 503 Service Unavailable SYNTHETIC_SECRET", "cloud_temporarily_unavailable")
] {
    let failure = CloudSetupQuestion.loginFailure(kind: "iclouddrive", detail: detail)
    require(failure.localizedDescription == expected && !failure.localizedDescription.contains("SYNTHETIC_SECRET"),
            "iCloud setup did not distinguish a verification, web approval, or service failure")
}
for detail in [
    "requestPCS: HTTP error 503: Service Unavailable SYNTHETIC_SECRET",
    "requestPCS: network is unreachable SYNTHETIC_SECRET"
] {
    let failure = CloudSetupQuestion.loginFailure(kind: "iclouddrive", detail: detail)
    require(failure.localizedDescription == "cloud_temporarily_unavailable" &&
            CloudProviderErrors.cooldown(failure) != nil &&
            !CloudSetupQuestion.requiresNewLogin(kind: "iclouddrive", error: failure),
            "retryable Apple request failure was mistaken for missing web approval")
}
print("PASS transient iCloud web-access requests stay retryable without requiring a new account sign-in")
for (detail, expected) in [
    ("trust token expired, please reauth SYNTHETIC_SECRET", "cloud_icloud_verification"),
    ("requestPCS(iclouddrive): HTTP error 500: Missing X-APPLE-WEBAUTH-TOKEN cookie SYNTHETIC_SECRET", "cloud_icloud_web_access"),
    ("requestPCS: timed out waiting for device approval SYNTHETIC_SECRET", "cloud_icloud_web_access"),
    ("requestPCS(iclouddrive): 503 Service Unavailable SYNTHETIC_SECRET", "cloud_temporarily_unavailable")
] {
    let failure = CloudProviderErrors.classify(Data(detail.utf8))
    require(failure.localizedDescription == expected && !failure.localizedDescription.contains("SYNTHETIC_SECRET"),
            "iCloud browsing lost the provider-specific recovery action")
}
print("PASS iCloud security code, expired trust token, web approval and temporary faults are distinct and redacted")
let dropboxDeniedCallback = """
    Code: ""
    Description: No code returned by remote server: access_denied: SYNTHETIC_PROVIDER_DETAIL
    """
let dropboxDenied = CloudSetupQuestion.loginFailure(kind: "dropbox", detail: dropboxDeniedCallback)
require(dropboxDenied.localizedDescription == "cloud_oauth_denied",
        "A denied rclone browser callback must map to the localized decline message")
require(CloudSetupQuestion.loginFailure(kind: "dropbox", detail: "access_denied was not returned").localizedDescription ==
        "cloud_login_incomplete", "An unrelated mention must not be reported as explicit user denial")
print("PASS Dropbox interprets the rclone callback denial without exposing provider details")
for (detail, key) in [("shared app retired SYNTHETIC_SECRET", "cloud_google_shared_unavailable"),
                      ("rate limit SYNTHETIC_SECRET", "cloud_rate_limited"),
                      ("shared quota invalid_grant SYNTHETIC_SECRET", "cloud_google_login_expired"),
                      ("HTTP 401 SYNTHETIC_SECRET", "cloud_google_login_expired")] {
    require(CloudSetupQuestion.loginFailure(kind: "drive", detail: detail).localizedDescription == key, "Google setup classification leaks/misclassifies reply")
}
let sharedQuestion = try CloudSetupQuestion.decode(Data(#"{"State":"shared","Option":{"Name":"config_shared_client_id","DefaultStr":"true"}}"#.utf8), kind: "drive")
require(sharedQuestion.automaticAnswer(kind: "drive") == nil, "shared Google client silently accepted")
require(sharedQuestion.automaticAnswer(kind: "drive", preferGoogleBrowser: true) == "true" &&
        sharedQuestion.automaticAnswer(kind: "dropbox", preferGoogleBrowser: true) == nil,
        "Only an explicit Google Drive add flow can select the standard browser path")
let customOnlyQuestion = try CloudSetupQuestion.decode(Data(#"{"State":"shared","Option":{"Name":"config_shared_client_id","Examples":[{"Value":"false"}]}}"#.utf8), kind: "drive")
require(customOnlyQuestion.automaticAnswer(kind: "drive", preferGoogleBrowser: true) == nil,
        "A publisher-only configuration question was treated as browser sign-in")
let ownGoogleApp = CloudSetupQuestion.Field.Choice(Value: "false", Help: "Own desktop application")
let googleBrowser = CloudSetupQuestion.Field.Choice(Value: "true", Help: "Browser sign-in")
require(sharedQuestion.initialChoiceValue(kind: "drive", choices: [ownGoogleApp, googleBrowser]) == "true",
        "Google browser sign-in must be selected independently of the menu order")
require(sharedQuestion.initialChoiceValue(kind: "drive", choices: [ownGoogleApp]).isEmpty,
        "Absence of browser sign-in must not silently choose a custom registration")
do {
    let technical = CloudSetupQuestion.Field.Choice(Value: "technical-library", Help: "AppData (personal)")
    let personal = CloudSetupQuestion.Field.Choice(Value: "chosen-personal", Help: "OneDrive (personal)")
    let business = CloudSetupQuestion.Field.Choice(Value: "choose-business", Help: "OneDrive (business)")
    let personalTitle = "Personal files (localized fixture)"
    func question(_ choices: [CloudSetupQuestion.Field.Choice], name: String = "config_driveid") throws -> CloudSetupQuestion {
        let input = CloudSetupQuestion(State: "driveid_final", Option: .init(Name: name, IsPassword: false, Required: true,
            DefaultStr: technical.Value, Examples: choices), Error: nil)
        return try .decode(JSONEncoder().encode(input), kind: "onedrive")
    }
    let offered = try question([technical, business, personal])
    let selected = offered.oneDriveSelection(kind: "onedrive", personalTitle: personalTitle)
    require(selected?.suggestedValue == personal.Value && selected?.choices.map(\.Value) == [personal.Value, business.Value, technical.Value] &&
        selected?.choices.first?.Help == personalTitle, "drive picker silently favoured the technical backend default")
    require(offered.automaticAnswer(kind: "onedrive") == nil && offered.oneDriveSelection(kind: "drive", personalTitle: personalTitle) == nil,
            "choice presentation bypassed user confirmation or affected another provider")
    require(try question([technical, business]).oneDriveSelection(kind: "onedrive", personalTitle: personalTitle)?.suggestedValue == business.Value,
            "regular work OneDrive was not preferred to the technical entry")
    require(try question([technical]).oneDriveSelection(kind: "onedrive", personalTitle: personalTitle)?.suggestedValue == nil,
            "a sole technical drive was silently preselected")
    require(try question([technical, personal, .init(Value: "also-personal", Help: "onedrive (PERSONAL)")])
        .oneDriveSelection(kind: "onedrive", personalTitle: personalTitle)?.suggestedValue == nil, "ambiguous personal drives require explicit selection")
    let duplicateLabel = try question([
        .init(Value: "first-12345678", Help: "OneDrive (personal)"),
        .init(Value: "second-12345678", Help: "onedrive (PERSONAL)"),
        .init(Value: "first-12345678", Help: "OneDrive (personal)"),
        .init(Value: "team-12345679", Help: "Site Documents"),
        .init(Value: "team-12345680", Help: "Site Documents"),
        .init(Value: "invalid/drive", Help: "Site Documents"),
    ]).oneDriveSelection(kind: "onedrive", personalTitle: personalTitle)
    let labels = duplicateLabel?.choices.compactMap(\.Help) ?? []
    require(duplicateLabel?.suggestedValue == nil &&
            duplicateLabel?.choices.map(\.Value) == ["first-12345678", "second-12345678", "team-12345679", "team-12345680"],
            "ambiguous personal choice auto-selected, lost a distinct ID, or displayed an invalid or repeated ID")
    require(labels.count == 4 && Set(labels).count == 4 && labels[0].hasPrefix(personalTitle) &&
            labels[1].hasPrefix(personalTitle) && labels[2].hasPrefix("Site Documents") && labels[3].hasPrefix("Site Documents"),
            "identical names or ID suffixes make different drives indistinguishable")
    require(try question([personal, personal]).oneDriveSelection(kind: "onedrive", personalTitle: personalTitle)?.suggestedValue == personal.Value,
            "a repeated response for the same drive created a false ambiguity")
    require(try question([technical, .init(Value: "invalid/drive", Help: "OneDrive (personal)")])
        .oneDriveSelection(kind: "onedrive", personalTitle: personalTitle)?.suggestedValue == nil, "invalid provider ID was recommended")
    require(try question([business, .init(Value: "invalid/drive", Help: "OneDrive (personal)")])
        .oneDriveSelection(kind: "onedrive", personalTitle: personalTitle)?.suggestedValue == nil,
            "invalid personal entry silently selected a different drive")
    require(try question([technical], name: "config_type").oneDriveSelection(kind: "onedrive", personalTitle: personalTitle) == nil &&
        question([]).oneDriveSelection(kind: "onedrive", personalTitle: personalTitle) == nil, "the chooser affected another step or removed manual entry")
    print("PASS OneDrive drive choice prioritizes identified stores, retains exact IDs, and requires explicit ambiguous or technical choices")
}
for provider in ["drive", "dropbox", "iclouddrive", "onedrive"] {
    let failure = CloudSetupQuestion.loginFailure(kind: provider, detail: "dial tcp 127.0.0.1:40123: i/o timeout")
    require(failure.localizedDescription == "cloud_temporarily_unavailable" && CloudProviderErrors.cooldown(failure) == 10,
            "setup network loss mistaken for an account failure")
}
require(CloudSetupQuestion.loginFailure(kind: "drive", detail: "dial tcp 127.0.0.1:401: connection refused").localizedDescription ==
        "cloud_temporarily_unavailable", "setup treated a three-digit port as an HTTP response")
print("PASS provider setup distinguishes connectivity failures from credential and verification errors")
do {
    let unsafeDetail = "config failed to refresh token: Error: Auth Error\nCode: \"\"\nDescription: No code returned by remote server: access_denied: SYNTHETIC_PRIVATE_DETAIL\nHelp: "
    for provider in ["drive", "onedrive", "dropbox"] {
        let denial = CloudSetupQuestion.loginFailure(kind: provider, detail: unsafeDetail)
        require(denial.localizedDescription == "cloud_oauth_denied" && !String(describing: denial.userInfo).contains("SYNTHETIC_PRIVATE_DETAIL"),
                "explicit OAuth refusal lost its own localized recovery action or exposed provider details")
        for detail in [#"{"error":"expired_token","error_description":"SYNTHETIC_PRIVATE_DETAIL"}"#,
                       "Description: No code returned by remote server: expired_token\r\nHelp: "] {
            require(CloudSetupQuestion.loginFailure(kind: provider, detail: detail).localizedDescription == "cloud_setup_expired",
                    "an explicit expired authorization did not direct the user to a new browser session")
        }
    }
    for detail in ["HTTP 503 Service Unavailable while fetching /access_denied.txt",
                   "Description: No code returned by remote server: access_denied_while_offline: HTTP 503 Service Unavailable"] {
        require(CloudSetupQuestion.loginFailure(kind: "onedrive", detail: detail).localizedDescription == "cloud_temporarily_unavailable",
                "an incidental filename or different status was interpreted as a refusal")
    }
    require(CloudSetupQuestion.loginFailure(kind: "iclouddrive", detail: "access_denied").localizedDescription == "cloud_icloud_signin_failed",
            "browser consent rules unexpectedly changed the Apple sign-in route")
    do {
        let script = "printf '%s' \"$RCLONE_TEST_ERROR\" >&2; exit 1"
        _ = try runner.run(URL(fileURLWithPath: "/bin/sh"), ["-c", script], id: "setup-denied",
                           environment: ["RCLONE_TEST_ERROR": unsafeDetail], setupKind: "onedrive")
        fatalError("backend refusal reported success")
    } catch { require((error as NSError).localizedDescription == "cloud_oauth_denied", "runner dropped the callback outcome") }
    print("PASS OAuth setup refusal and expiry remain distinct, redact details and preserve ordinary network errors")
}
do {
    _ = try runner.run(URL(fileURLWithPath: "/bin/sleep"), ["10"], id: "setup-timeout", timeout: 0.2, setupKind: "drive")
    fatalError("expired setup accepted")
} catch { require((error as NSError).localizedDescription == "cloud_setup_expired", "setup timeout lacks restart guidance") }
require(CloudSetupQuestion.browserURL(Data("http://127.0.0.1:53682/auth?state=abcdefghijklmnopqrstuv\n".utf8))?.host == "127.0.0.1", "valid backend loopback URL missing")
for url in ["https://evil.invalid/auth?state=abcdefghijklmnopqrstuv", "http://127.0.0.1:1234/auth?state=abcdefghijklmnopqrstuv", "http://127.0.0.1:53682/auth?state=abcdefghijklmnopqrstuvEXTRA"] {
    require(CloudSetupQuestion.browserURL(Data(url.utf8)) == nil, "untrusted sign-in URL accepted")
}
print("PASS cloud setup question boundaries, explicit passwords, personal Google Drive default, sanitized Apple errors and loopback-only browser routing")
let stdinResult = try runner.run(URL(fileURLWithPath: "/bin/cat"), [], id: "private-input", input: Data("synthetic-private-input".utf8))
require(String(decoding: stdinResult, as: UTF8.self) == "synthetic-private-input", "private stdin not delivered")
let envResult = try runner.run(URL(fileURLWithPath: "/usr/bin/python3"), ["-c", "import os; print(os.environ.get('RCLONE_RESULT',''))"], id: "private-answer", environment: ["RCLONE_RESULT": "synthetic;not-a-shell"])
require(String(decoding: envResult, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "synthetic;not-a-shell", "private answer not delivered literally")
rejects { _ = try runner.run(URL(fileURLWithPath: "/bin/cat"), [], id: "invalid-env", environment: ["DYLD_INSERT_LIBRARIES": "untrusted"]) }
print("PASS bounded private stdin/config-answer environment and refusal of executable-loading environment overrides")
if CommandLine.arguments.contains("--benchmark-runtime") {
    let runtime = RcloneRuntime(runner: runner)
    let executable = try runtime.executable(id: "benchmark-prime")
    let fullStart = Date()
    for _ in 0..<20 { _ = try RcloneRuntime.hash(executable) }
    let full = Date().timeIntervalSince(fullStart)
    let cachedStart = Date()
    for _ in 0..<20 { _ = try RcloneRuntime(runner: runner).executable(id: "benchmark-cache") }
    let cached = Date().timeIntervalSince(cachedStart)
    print(String(format: "BENCHMARK 20 executable checks: full %.4fs, validated identity %.4fs, speedup %.1fx", full, cached, full / max(cached, 0.000001)))
}
if CommandLine.arguments.contains("--install") {
    let installRoot = binaryRoot.appendingPathComponent("official-install", isDirectory: true)
    let runtime = RcloneRuntime(root: installRoot, runner: runner)
    runtime.status = { print($0); fflush(stdout) }
    let binary = try runtime.executable(id: "official-install")
    let version = try runner.run(binary, ["version"], id: "installed-version")
    require(String(decoding: version, as: UTF8.self).hasPrefix("rclone v"), "installed runtime version missing")
    let marker = installRoot.appendingPathComponent("binary-sha256.txt")
    require(try String(contentsOf: marker, encoding: .utf8) == RcloneRuntime.hash(binary), "published runtime digest differs")
    require(try RcloneRuntime(root: installRoot, runner: runner).executable(id: "official-reopen") == binary,
            "fresh official install was refused on reopen")
    let configFixture = URL(fileURLWithPath: "/private/tmp/OpenCommander-Rclone-Config-" + UUID().uuidString)
    try Data("[fixture]\ntype = local\n".utf8).write(to: configFixture, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: configFixture) }
    let profiles = try runner.run(binary, ["listremotes", "--json", "--config", configFixture.path], id: "list-profiles")
    print(String(decoding: profiles, as: UTF8.self)) // Synthetic, contains no credentials.
    print("PASS official checksum-verified runtime install and synthetic config metadata listing")
    let setupFixture = URL(fileURLWithPath: "/private/tmp/OpenCommander-Rclone-Setup-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: setupFixture) }
    let setup = try runner.run(binary, ["--config", setupFixture.path, "config", "create", "oc_synthetic", "iclouddrive", "--all", "--non-interactive"], id: "apple-first-question", maximumOutput: 262144)
    let initialService = try CloudSetupQuestion.decode(setup, kind: "iclouddrive")
    require(initialService.automaticAnswer(kind: "iclouddrive") == "drive", "actual backend did not select Drive service")
    let appleStep = try runner.run(binary, ["--config", setupFixture.path, "config", "update", "oc_synthetic", "--continue", "--non-interactive"], id: "apple-id-question", maximumOutput: 262144,
        environment: ["RCLONE_STATE": initialService.State!, "RCLONE_RESULT": "drive"])
    let initialApple = try CloudSetupQuestion.decode(appleStep, kind: "iclouddrive")
    require(!initialApple.complete && initialApple.Option?.Name == "apple_id", "actual backend skipped Apple ID")
    let obscuredInput = try runner.run(binary, ["obscure", "-"], id: "actual-password-wire", input: Data("synthetic-not-an-account-password\n".utf8))
    require(CloudConfigurationValidator.obscured(String(decoding: obscuredInput, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)), "actual stdin password encoding failed")
    print("PASS actual private rclone Apple setup starts at explicit Apple ID; synthetic password encoded over stdin without credential arguments")
    let cloudFixture = URL(fileURLWithPath: "/private/tmp/OpenCommander-Rclone-Files-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: cloudFixture.appendingPathComponent("source/Empty"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: cloudFixture) }
    try Data("verified fixture".utf8).write(to: cloudFixture.appendingPathComponent("source/Grüsse.txt"))
    try Data("[fixture]\ntype = alias\nremote = \(cloudFixture.path)\n".utf8).write(to: configFixture)
    let localProfile = CloudConnection(name: "Synthetic only", kind: "drive", remote: "fixture", configPath: configFixture.path)
    // Command-plan test against a strictly local alias; the app transport
    // deliberately refuses alias configs for a profile claiming to be Drive.
    _ = try runner.run(binary, RcloneCommandPlan.arguments(profile: localProfile, operation: "copytree", path: "source", destination: "copy"), id: "local-copy")
    require(FileManager.default.fileExists(atPath: cloudFixture.appendingPathComponent("copy/Empty").path), "empty cloud folder lost")
    require(try Data(contentsOf: cloudFixture.appendingPathComponent("copy/Grüsse.txt")) == Data("verified fixture".utf8), "cloud copy bytes differ")
    try Data("do not overwrite".utf8).write(to: cloudFixture.appendingPathComponent("copy/Grüsse.txt"))
    rejects { _ = try runner.run(binary, RcloneCommandPlan.arguments(profile: localProfile, operation: "copytree", path: "source", destination: "copy"), id: "immutable-copy") }
    require(try Data(contentsOf: cloudFixture.appendingPathComponent("copy/Grüsse.txt")) == Data("do not overwrite".utf8), "immutable copy replaced existing file")
    print("PASS actual rclone command plan: Unicode tree, empty directories and immutable replacement refusal on local fixture")
}

@MainActor func verifyGoogleSetupQuotaRetry() async throws {
    let quota = CloudProviderErrors.temporary("cloud_google_quota", cooldown: 60)
    var reads = 0
    var delays: [TimeInterval] = []
    try await CloudSetupQuestion.verifyFirstListing(retryGoogleQuota: true, read: {
        reads += 1
        require(reads == 1 || delays == [60], "Google list retried before honoring provider cooldown")
        if reads == 1 { throw quota }
    }, waitForQuota: { delays.append($0) })
    require(reads == 2 && delays == [60], "A fresh Google login did not retry its first listing exactly once")

    for (retry, failure, expectedReads) in [
        (true, quota, 2),
        (false, quota, 1),
        (true, CloudProviderErrors.temporary("cloud_google_quota", cooldown: 121), 1),
        (true, CloudProviderErrors.temporary("cloud_timeout", cooldown: 10), 1),
        (true, CloudConnection.failure("cloud_google_login_expired"), 1)
    ] {
        reads = 0
        delays = []
        do {
            try await CloudSetupQuestion.verifyFirstListing(retryGoogleQuota: retry, read: {
                reads += 1
                throw failure
            }, waitForQuota: { delays.append($0) })
            fatalError("Failed list was accepted as a verified connection")
        } catch let actual as NSError {
            require(actual.domain == failure.domain && actual.code == failure.code &&
                    actual.localizedDescription == failure.localizedDescription, "Wrong list failure propagated")
        }
        require(reads == expectedReads && delays == (expectedReads == 2 ? [60] : []),
                "Automatic quota retry escaped its bounded setup path")
    }

    reads = 0
    do {
        try await CloudSetupQuestion.verifyFirstListing(retryGoogleQuota: true, read: {
            reads += 1
            throw quota
        }, waitForQuota: { _ in throw CancellationError() })
        fatalError("Cancel during Google cooldown was ignored")
    } catch is CancellationError {
        require(reads == 1, "Cancel during Google cooldown started another provider request")
    }
    print("PASS Google browser setup retries explicit quota once, preserves errors and honors cancellation")
}

var setupQuotaTestComplete = false
Task { @MainActor in
    do { try await verifyGoogleSetupQuotaRetry() }
    catch { fatalError("Google setup quota verification failed: \(error)") }
    setupQuotaTestComplete = true
}
let setupQuotaTestDeadline = Date(timeIntervalSinceNow: 5)
while !setupQuotaTestComplete, Date() < setupQuotaTestDeadline {
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
}
require(setupQuotaTestComplete, "Google setup quota verification ran out of time")
