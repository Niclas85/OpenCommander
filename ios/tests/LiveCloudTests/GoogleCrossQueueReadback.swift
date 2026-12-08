import Foundation
import CryptoKit
import Darwin

/// Independent read-only acceptance for one explicit UUID fixture and its
/// same-account Google aliases. Never logs in, grants access or mutates Drive.
@main private struct GoogleCrossQueueReadback {
    struct Manifest: Decodable {
        let fixture, sourceEndpoint, targetEndpoint, sourcePath, targetProfileRoot, name, sha256: String
        let bytes: Int
        let jobID: UUID
    }
    struct Queue: Decodable {
        struct Job: Decodable {
            struct Request: Decodable {
                struct Binding: Decodable { let endpoint, account: String }
                struct Scope: Decodable { let namespace: String; let components: [String]; let parentProviderID, directoryProviderID: String? }
                let checkpoint: UUID; let kind: String; let bindings: [Binding]; let remote: [Scope]
            }
            let id: UUID; let state: String; let historyCommitted: Bool?; let request: Request
        }
        let jobs: [Job]
    }
    static func main() {
        guard CommandLine.arguments.count == 3, ["--verify-retained", "--verify-undone"].contains(CommandLine.arguments[1]) else { exit(64) }
        let undone = CommandLine.arguments[1] == "--verify-undone"
        var phase = "fixture"
        do {
            let raw = CommandLine.arguments[2], prefix = "/private/tmp/OpenCommander-MacUITest-"
            guard raw.hasPrefix(prefix), UUID(uuidString: String(raw.dropFirst(prefix.count))) != nil,
                  let physical = realpath(raw, nil) else { throw CloudConnection.failure("cloud_invalid") }
            defer { free(physical) }
            guard String(cString: physical) == raw else { throw CloudConnection.failure("cloud_invalid") }
            let root = URL(fileURLWithPath: raw), store = try CommanderPrivateStore(root)
            func read(_ name: String) throws -> Data {
                guard let bytes = try store.read(name, maximum: 64 * 1024) else { throw CloudConnection.failure("cloud_invalid") }; return bytes
            }
            phase = "manifest"
            let manifest = try JSONDecoder().decode(Manifest.self, from: read("GoogleQueueCrossManifest.json"))
            let source = try JSONDecoder().decode(CloudConnection.self, from: read("GoogleQueueFixture.json"))
            let peers = try JSONDecoder().decode([CloudConnection].self, from: read("GoogleQueuePeerFixture.json"))
            guard manifest.fixture == raw, manifest.bytes <= 1024 * 1024, manifest.name.hasPrefix("OpenCommander-DirectoryAnchor-"),
                  UUID(uuidString: String(manifest.name.dropFirst("OpenCommander-DirectoryAnchor-".count).dropLast(4))) != nil,
                  manifest.sourceEndpoint == "cloud:" + source.id,
                  manifest.sourcePath == "/OpenCommander-Google-QA-20261017-9hIyW4/" + manifest.name,
                  let target = peers.first(where: { "cloud:" + $0.id == manifest.targetEndpoint }),
                  target.root == manifest.targetProfileRoot, target.root == "OpenCommander-Google-QA-20261017-9hIyW4/Backend",
                  target.remote == source.remote, target.configPath == source.configPath else { throw CloudConnection.failure("cloud_invalid") }
            phase = "profiles"
            try source.validate(); try target.validate()
            phase = "queue"
            let qs = try CommanderPrivateStore(root.appendingPathComponent("CloudTransfers"))
            guard let bytes = try qs.read("queue-v1.json", maximum: 4 * 1024 * 1024),
                  let job = try JSONDecoder().decode(Queue.self, from: bytes).jobs.first(where: { $0.id == manifest.jobID }),
                  job.request.kind == "crossMove", job.request.bindings.count == 2, job.request.remote.count == 4,
                  undone ? (job.state == "completed" && job.historyCommitted == true) : (job.state == "paused" && job.historyCommitted != true)
            else { throw CloudConnection.failure("cloud_changed") }
            phase = "retention-marker"
            let ready = try String(data: read("CloudMoveRetentionReady.txt"), encoding: .utf8).flatMap(UUID.init(uuidString:))
            guard let ready else { throw CloudConnection.failure("cloud_invalid") }
            if !undone {
                phase = "nested-retention"
                let nested = root.appendingPathComponent("CloudJournals/CrossCloudMoves/" + job.request.checkpoint.uuidString + "/move/" + ready.uuidString + ".json")
                let bytes = try Data(contentsOf: nested)
                guard bytes.count <= 64 * 1024, let value = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                      value["id"] as? String == ready.uuidString,
                      value["endpoint"] as? String == manifest.sourceEndpoint,
                      let object = value["source"] as? [String: Any], object["path"] as? String == manifest.sourcePath,
                      let uploaded = value["uploaded"] as? [String: Any], uploaded["endpoint"] as? String == manifest.targetEndpoint
                else { throw CloudConnection.failure("cloud_changed") }
            }
            phase = "original-identity"
            let previous = try JSONSerialization.jsonObject(with: read("GoogleQueueDirectoryAnchorReadbackResults.json")) as? [[String: String]]
            guard let originalID = previous?.first(where: { $0["name"] == manifest.name })?["providerID"] else { throw CloudConnection.failure("cloud_changed") }
            let output = root.appendingPathComponent("GoogleCrossReadback-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            func verify(_ profile: CloudConnection, paths: [(String, Bool, String)]) throws -> [[String: String]] {
                phase = "configuration"
                let lease = try CloudConfigurationLease(profile)
                try lease.validateStorageConfiguration()
                guard job.request.bindings.contains(where: { $0.endpoint == "cloud:" + profile.id && $0.account == "cloud:" + profile.id + ":" + lease.identity }) else { throw CloudConnection.failure("cloud_config_changed") }
                let runner = RcloneProcessRunner(), id = UUID().uuidString
                defer { runner.finish(id) }
                let runtime = RcloneRuntime(runner: runner)
                guard FileManager.default.isExecutableFile(atPath: runtime.root.appendingPathComponent("rclone").path) else { throw CloudConnection.failure("cloud_invalid") }
                phase = "runtime"
                let binary = try runtime.executable(id: id)
                func run(_ op: String, _ path: String, local: URL? = nil) throws -> Data {
                    guard ["stat", "list", "download"].contains(op) else { throw CloudConnection.failure("cloud_invalid") }
                    try lease.checkSource()
                    let args = try RcloneCommandPlan.arguments(profile: lease.profile, operation: op, path: path, destination: nil, local: local)
                    let bytes = try runner.run(binary, args, id: id, timeout: 60, maximumOutput: 32 * 1024 * 1024)
                    try lease.checkSource(); return bytes
                }
                _ = try run("stat", "")
                let http = CloudStorageMetadataHTTP(provider: .google); defer { http.close() }
                let deadline = ProcessInfo.processInfo.systemUptime + 180
                func check() throws { try lease.checkSource(); guard ProcessInfo.processInfo.systemUptime < deadline else { throw CloudConnection.failure("cloud_timeout") } }
                func proof(_ path: String) throws -> CloudStorageRoot {
                    try lease.storageRoot(entryPath: path, get: { token, resource, query in try http.get(token: token, resource: resource, query: query, check: check) }, check: check)
                }
                var results: [[String: String]] = []
                for (path, exists, label) in paths {
                    phase = "proof-" + label
                    let before = try proof(path), parent = (path as NSString).deletingLastPathComponent
                    try GoogleEntryBackendProof.validate(before, path: path, parent: run("stat", parent), listing: run("list", parent))
                    guard before.entryExists == exists,
                          job.request.remote.contains(where: { $0.namespace == before.namespace && $0.components == Array(before.components.dropLast()) && $0.directoryProviderID == before.entryParentProviderID })
                    else { throw CloudConnection.failure("cloud_changed") }
                    if exists {
                        guard before.entryIsDirectory == false else { throw CloudConnection.failure("cloud_changed") }
                        let file = output.appendingPathComponent(label + ".txt"); _ = try run("download", path, local: file)
                        let data = try Data(contentsOf: file), hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                        guard data.count == manifest.bytes, hash == manifest.sha256,
                              label != "source" || before.entryProviderID == originalID else { throw CloudConnection.failure("cloud_changed") }
                        if label == "retained" { guard before.entryProviderID == originalID else { throw CloudConnection.failure("cloud_changed") } }
                        results.append(["label": label, "sha256": hash, "providerID": before.entryProviderID ?? ""])
                    } else { results.append(["label": label, "absent": "true"]) }
                    guard try proof(path) == before else { throw CloudConnection.failure("cloud_changed") }
                }
                try lease.commit(); return results
            }
            let path = String(manifest.sourcePath.dropFirst()), parent = (path as NSString).deletingLastPathComponent
            let sourcePaths: [(String, Bool, String)] = undone ? [(path, true, "source")] : [(path, false, "source"), (parent + "/.OpenCommander-Moved-" + ready.uuidString, true, "retained")]
            // Each lease is released before opening the same config for the
            // other alias; the verifier must not deadlock its own config lock.
            var results = try verify(source, paths: sourcePaths)
            results += try verify(target, paths: [(manifest.name, !undone, "target")])
            try store.write(try JSONEncoder().encode(results), name: undone ? "GoogleQueueCrossUndoReadbackResults.json" : "GoogleQueueCrossRetainedReadbackResults.json", maximum: 64 * 1024)
            print("PASS cross queue \(undone ? "Undo" : "paused retention"): actual account/parent/item identities and exact bytes; zero provider writes")
        } catch {
            let issue = error as NSError
            let reason = issue.domain == "OpenCommander.Cloud" && issue.localizedDescription.range(of: #"^cloud_[a-z0-9_]+$"#, options: .regularExpression) != nil ? issue.localizedDescription : "sanitized-\(issue.code)"
            print("UNAVAILABLE cross queue readback; phase=\(phase); reason=\(reason); zero provider writes")
            exit(2)
        }
    }
}
