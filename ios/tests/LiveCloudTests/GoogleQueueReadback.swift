import Foundation
import Darwin
import CryptoKit

/// Read-only remote verification of the two UUID-named files admitted by the
/// visible native queue test. No login, provider writes or runtime download.
@main private struct GoogleQueueReadback {
    struct Manifest: Decodable { struct File: Decodable { let name, source, sha256: String; let bytes: Int }; let fixture, sourceDirectory: String; let files: [File] }
    struct Queue: Decodable { struct Job: Decodable { struct Request: Decodable { struct Binding: Decodable { let endpoint, account: String }; let checkpoint: UUID; struct Scope: Decodable { let namespace: String; let components: [String]; let parentProviderID, directoryProviderID: String? }; let kind, source, destination: String; let bindings: [Binding]; let remote: [Scope] }; let id: UUID; let state: String; let historyCommitted: Bool?; let request: Request }; let jobs: [Job] }
    static func main() {
        setbuf(stdout, nil)
        guard CommandLine.arguments.count == 3, ["--verify-owned-files", "--verify-replacing-move", "--verify-move-undo", "--verify-directory-anchor"].contains(CommandLine.arguments[1]) else { exit(64) }
        let moving = ["--verify-replacing-move", "--verify-move-undo"].contains(CommandLine.arguments[1]), undone = CommandLine.arguments[1] == "--verify-move-undo", directoryTest = CommandLine.arguments[1] == "--verify-directory-anchor"
        var lease: CloudConfigurationLease?, phase = "own-fixture"
        do {
            let requested = CommandLine.arguments[2], prefix = "/private/tmp/OpenCommander-MacUITest-"
            guard requested.hasPrefix(prefix), UUID(uuidString: String(requested.dropFirst(prefix.count))) != nil,
                  let physical = realpath(requested, nil) else { throw CloudConnection.failure("cloud_invalid") }
            defer { free(physical) }
            guard String(cString: physical) == requested else { throw CloudConnection.failure("cloud_invalid") }
            let root = URL(fileURLWithPath: requested, isDirectory: true), store = try CommanderPrivateStore(root)
            guard let source = try store.read("GoogleQueueLiveManifest.json", maximum: 64 * 1024),
                  let profileData = try store.read("GoogleQueueFixture.json", maximum: 64 * 1024) else { throw CloudConnection.failure("cloud_invalid") }
            let manifest = try JSONDecoder().decode(Manifest.self, from: source), profile = try JSONDecoder().decode(CloudConnection.self, from: profileData)
            try profile.validate()
            guard manifest.fixture == requested, manifest.files.count == 2, profile.kind == "drive",
                  Set(manifest.files.map(\.name)).count == 2 else { throw CloudConnection.failure("cloud_invalid") }
            let queueStore = try CommanderPrivateStore(root.appendingPathComponent("CloudTransfers"))
            guard let bytes = try queueStore.read("queue-v1.json", maximum: 32 * 1024 * 1024) else { throw CloudConnection.failure("cloud_invalid") }
            let queue = try JSONDecoder().decode(Queue.self, from: bytes), endpoint = "cloud:" + profile.id
            var move: [String: Any] = [:]
            if moving {
                guard let data = try store.read("GoogleQueueMoveManifest.json", maximum: 64 * 1024),
                      let value = try JSONSerialization.jsonObject(with: data) as? [String: Any], value["fixture"] as? String == requested else { throw CloudConnection.failure("cloud_invalid") }
                move = value
            }
            var files = moving ? manifest.files.filter { $0.name == move["name"] as? String } : manifest.files
            if directoryTest {
                guard let bytes = try store.read("GoogleQueueDirectoryAnchorManifest.json", maximum: 64 * 1024),
                      let own = try JSONSerialization.jsonObject(with: bytes) as? [String: Any], own["fixture"] as? String == requested,
                      let name = own["name"] as? String, let source = own["source"] as? String,
                      let hash = own["sha256"] as? String, let count = own["bytes"] as? Int,
                      name.hasPrefix("OpenCommander-DirectoryAnchor-") else { throw CloudConnection.failure("cloud_invalid") }
                files = [.init(name: name, source: source, sha256: hash, bytes: count)]
            }
            let jobs = queue.jobs.filter { job in job.request.kind == (moving ? "replacement" : "upload") && files.contains { $0.source == job.request.source || URL(fileURLWithPath: $0.source).standardizedFileURL.path == URL(fileURLWithPath: job.request.source).standardizedFileURL.path } }
            guard files.count == (moving || directoryTest ? 1 : 2), jobs.count == files.count, jobs.allSatisfy({ $0.state == "completed" && $0.historyCommitted == true }) else { throw CloudConnection.failure("cloud_changed") }
            phase = "existing-configuration"
            let selected = try CloudConfigurationLease(profile); lease = selected
            try selected.validateStorageConfiguration()
            guard jobs.allSatisfy({ $0.request.bindings.count == 1 && $0.request.bindings.allSatisfy { $0.endpoint == endpoint && $0.account == endpoint + ":" + selected.identity } }) else { throw CloudConnection.failure("cloud_config_changed") }
            let runner = RcloneProcessRunner(), requestID = UUID().uuidString; defer { runner.finish(requestID) }
            let runtime = RcloneRuntime(runner: runner)
            guard FileManager.default.isExecutableFile(atPath: runtime.root.appendingPathComponent("rclone").path) else { throw CloudConnection.failure("cloud_invalid") }
            let binary = try runtime.executable(id: requestID)
            func run(_ operation: String, _ path: String, local: URL? = nil) throws -> Data {
                try selected.checkSource()
                let args = try RcloneCommandPlan.arguments(profile: selected.profile, operation: operation, path: path, destination: nil, local: local)
                let result = try runner.run(binary, args, id: requestID, timeout: 60, maximumOutput: 32 * 1024 * 1024)
                try selected.checkSource(); return result
            }
            _ = try run("stat", "")
            let http = CloudStorageMetadataHTTP(provider: .google); defer { http.close() }
            let deadline = ProcessInfo.processInfo.systemUptime + 180
            func check() throws { try selected.checkSource(); guard ProcessInfo.processInfo.systemUptime < deadline else { throw CloudConnection.failure("cloud_timeout") } }
            func proof(_ path: String) throws -> CloudStorageRoot {
                try selected.storageRoot(entryPath: path, get: { token, resource, query in try http.get(token: token, resource: resource, query: query, check: check) }, check: check)
            }
            let received = root.appendingPathComponent("GoogleQueueReadback-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: received, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            var results: [[String: String]] = []
            for file in files {
                guard (directoryTest ? file.name.hasPrefix("OpenCommander-DirectoryAnchor-") : file.name.hasPrefix("OpenCommander-QueueLive-")), CloudConnection.validName(file.name), file.bytes <= 1024 * 1024,
                      file.source == manifest.sourceDirectory + "/" + file.name,
                      manifest.sourceDirectory.hasPrefix(requested + "/QueueSource-"),
                      let job = jobs.first(where: { URL(fileURLWithPath: $0.request.source).lastPathComponent == file.name }) else { throw CloudConnection.failure("cloud_invalid") }
                let path: String
                if moving {
                    guard move["remoteFolder"] as? String == "OpenCommander-Google-QA-20261017-9hIyW4",
                          move["jobID"] as? String == job.id.uuidString, move["source"] as? String == file.source else { throw CloudConnection.failure("cloud_invalid") }
                    path = "OpenCommander-Google-QA-20261017-9hIyW4/" + file.name
                } else {
                    guard job.request.destination.hasPrefix(endpoint + ":/") else { throw CloudConnection.failure("cloud_invalid") }
                    path = String(job.request.destination.dropFirst((endpoint + ":/").count))
                }
                guard CloudConnection.validRelative(path), path.hasPrefix("OpenCommander-Google-QA-20261017-9hIyW4/"), (path as NSString).lastPathComponent == file.name else { throw CloudConnection.failure("cloud_invalid") }
                phase = "entry-proof"
                let before = try proof(path), parent = (path as NSString).deletingLastPathComponent
                try GoogleEntryBackendProof.validate(before, path: path, parent: run("stat", parent), listing: run("list", parent))
                guard before.entryExists == true, before.entryIsDirectory == false else { throw CloudConnection.failure("cloud_changed") }
                if directoryTest {
                    guard job.request.remote.count == 1, let scope = job.request.remote.first,
                          scope.namespace == before.namespace, scope.components == before.components,
                          scope.parentProviderID != nil, scope.parentProviderID == before.entryParentProviderID,
                          scope.directoryProviderID == nil else { throw CloudConnection.failure("cloud_changed") }
                }
                phase = "download-owned-file"
                let copy = received.appendingPathComponent(file.name); _ = try run("download", path, local: copy)
                let data = try Data(contentsOf: copy)
                func hash(_ value: Data) -> String { SHA256.hash(data: value).map { String(format: "%02x", $0) }.joined() }
                let digest = hash(data)
                if moving {
                    guard let recovery = move["localRecovery"] as? String,
                          recovery.hasPrefix(manifest.sourceDirectory + "/.OpenCommander-Moved-"),
                          UUID(uuidString: String(recovery.suffix(36))) != nil,
                          let expected = move[undone ? "oldRemoteSHA256" : "newSourceSHA256"] as? String,
                          digest == expected else { throw CloudConnection.failure("cloud_changed") }
                    let original = URL(fileURLWithPath: file.source)
                    if undone {
                        guard hash(try Data(contentsOf: original)) == move["newSourceSHA256"] as? String,
                              let priorData = try store.read("GoogleQueueReadbackResults.json", maximum: 64 * 1024),
                              let prior = try JSONSerialization.jsonObject(with: priorData) as? [[String: String]],
                              prior.first(where: { $0["name"] == file.name })?["providerID"] == before.entryProviderID else { throw CloudConnection.failure("cloud_changed") }
                    } else {
                        guard !FileManager.default.fileExists(atPath: original.path),
                              try Data(contentsOf: URL(fileURLWithPath: recovery)) == data else { throw CloudConnection.failure("cloud_changed") }
                    }
                } else {
                    guard data == (try Data(contentsOf: URL(fileURLWithPath: file.source))), data.count == file.bytes, digest == file.sha256 else { throw CloudConnection.failure("cloud_changed") }
                }
                guard try proof(path) == before else { throw CloudConnection.failure("cloud_changed") }
                results.append(["name": file.name, "sha256": digest, "jobID": job.id.uuidString, "providerID": before.entryProviderID ?? ""])
                print("PASS native queued Google file: independently downloaded exact bytes and same API/backend object identity")
            }
            try selected.commit(); lease = nil
            try store.write(try JSONEncoder().encode(results), name: directoryTest ? "GoogleQueueDirectoryAnchorReadbackResults.json" : moving ? (undone ? "GoogleQueueMoveUndoReadbackResults.json" : "GoogleQueueMoveReadbackResults.json") : "GoogleQueueReadbackResults.json", maximum: 64 * 1024)
            print("PASS GOOGLE_QUEUE_READBACK_TOTAL \(files.count); mode=\(CommandLine.arguments[1]); existing account, only own UUID files read; zero provider writes")
        } catch {
            let issue = error as NSError
            let reason = issue.domain == "OpenCommander.Cloud" && issue.localizedDescription.range(of: #"^cloud_[a-z0-9_]+$"#, options: .regularExpression) != nil ? issue.localizedDescription : "sanitized-\(issue.code)"
            try? lease?.commit()
            print("UNAVAILABLE Google queue readback phase=\(phase); reason=\(reason); zero provider writes")
            exit(2)
        }
    }
}
