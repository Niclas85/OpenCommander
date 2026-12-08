import Foundation
import Darwin
import CryptoKit

/// Explicit, standalone live check. Uses the single existing Google profile,
/// no sign-in or new grants; only a unique disposable file is written.
@main private struct GoogleEntryLive {
    static func main() {
        setbuf(stdout, nil)
        guard CommandLine.arguments.count == 3, ["--run-owned-fixture", "--check-reopen"].contains(CommandLine.arguments[1]) else {
            print("Usage: GoogleEntryLive --run-owned-fixture|--check-reopen OWNED_PRIVATE_DIRECTORY"); exit(64)
        }
        let reopening = CommandLine.arguments[1] == "--check-reopen"
        var lease: CloudConfigurationLease?
        var phase = "preflight"
        var intentWritten = false
        do {
            phase = "owned-directory"
            let requested = CommandLine.arguments[2]
            guard requested.hasPrefix("/private/tmp/OpenCommander-GoogleEntryLive-"), let physical = realpath(requested, nil) else { throw CloudConnection.failure("cloud_invalid") }
            defer { free(physical) }
            guard String(cString: physical) == requested else { throw CloudConnection.failure("cloud_invalid") }
            // Cocoa standardization rewrites the normal /private/tmp alias to
            // /tmp. Validate the physical spelling first; the private store
            // additionally walks every component with O_NOFOLLOW.
            let root = URL(fileURLWithPath: requested, isDirectory: true)
            guard (try root.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true else { throw CloudConnection.failure("cloud_invalid") }
            let store = try CommanderPrivateStore(root)
            let previous = try store.read("intent.json", maximum: 8192)
            let saved = try previous.map { try JSONDecoder().decode([String: String].self, from: $0) }
            guard reopening ? saved?["phase"] == "verified-trash" : previous == nil else { throw CloudConnection.failure("cloud_invalid") }
            func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
            phase = "profile-selection"
            guard let data = UserDefaults(suiteName: "com.github.niklaus85.OpenCommander")?.data(forKey: CloudConnection.defaultsKey), data.count <= 1024 * 1024 else { throw CloudConnection.failure("cloud_invalid") }
            let profiles = try JSONDecoder().decode([CloudConnection].self, from: data)
            let google = profiles.filter { $0.kind == "drive" && (!reopening || $0.id == saved?["profile"]) }
            guard profiles.count <= 100, google.count == 1, let profile = google.first else { throw CloudConnection.failure("cloud_invalid") }
            try profile.validate()
            phase = "configuration-lease"
            let selected = try CloudConfigurationLease(profile); lease = selected
            try selected.validateStorageConfiguration()
            let runner = RcloneProcessRunner(), requestID = UUID().uuidString
            defer { runner.finish(requestID) }
            let runtime = RcloneRuntime(runner: runner)
            phase = "runtime-check"
            guard FileManager.default.isExecutableFile(atPath: runtime.root.appendingPathComponent("rclone").path) else { throw CloudConnection.failure("cloud_invalid") }
            let binary = try runtime.executable(id: requestID)
            func run(_ operation: String, _ path: String, target: String? = nil, local: URL? = nil) throws -> Data {
                try selected.checkSource()
                var arguments = try RcloneCommandPlan.arguments(profile: selected.profile, operation: operation,
                    path: path, destination: target, local: local)
                if operation == "deletefile", let separator = arguments.firstIndex(of: "--") {
                    arguments.insert("--drive-use-trash=true", at: separator)
                }
                let value = try runner.run(binary, arguments, id: requestID, timeout: operation == "list" ? 60 : 30,
                    maximumOutput: operation == "list" ? 32 * 1024 * 1024 : 1024 * 1024)
                try selected.checkSource(); return value
            }
            phase = "root-refresh"
            _ = try run("stat", "") // Existing backend's ordinary saved-token refresh.
            let http = CloudStorageMetadataHTTP(provider: .google); defer { http.close() }
            let deadline = ProcessInfo.processInfo.systemUptime + 240
            func check() throws {
                try selected.checkSource()
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw CloudConnection.failure("cloud_timeout") }
            }
            func get(_ token: String, _ resource: String, _ query: [URLQueryItem]) throws -> Data {
                try http.get(token: token, resource: resource, query: query, check: check)
            }
            if reopening {
                phase = "fresh-process-binding"
                let proof = try selected.storageRoot(get: get, check: check)
                guard digest(Data(selected.identity.utf8)) == saved?["bindingSHA256"], proof.namespace == saved?["storageNamespace"],
                      digest(try JSONEncoder().encode(proof.components)) == saved?["parentPathSHA256"] else { throw CloudConnection.failure("cloud_config_changed") }
                try selected.commit(); lease = nil
                print("PASS fresh process: saved Google connection and same account/storage/root reopened without login, permissions or content mutation")
                return
            }
            func proof(_ name: String) throws -> CloudStorageRoot {
                phase = "entry-metadata"
                let value = try selected.storageRoot(entryPath: name, get: get, check: check)
                let parentPath = (name as NSString).deletingLastPathComponent
                let parent = try run("stat", parentPath), listing = try run("list", parentPath)
                phase = "entry-backend-verify"
                let directory = try JSONDecoder().decode(RcloneListingItem.self, from: parent)
                print("CHECK owned entry parent: directory=\(directory.IsDir), ID-present=\(directory.ID != nil), ID-matches=\(directory.ID == value.entryParentProviderID), virtual-root=\(directory.ID == nil && directory.Name.isEmpty && directory.Path.isEmpty && directory.Size == -1)")
                try GoogleEntryBackendProof.validate(value, path: name, parent: parent, listing: listing)
                phase = "entry-revalidation"
                guard try selected.storageRoot(entryPath: name, get: get, check: check) == value else { throw CloudConnection.failure("cloud_changed") }
                return value
            }
            func stat(_ name: String) throws -> RcloneListingItem {
                let item = try JSONDecoder().decode(RcloneListingItem.self, from: run("stat", name))
                try item.validate(); guard item.Name == name, !item.IsDir, let id = item.ID, GoogleDriveStorageResolver.validID(id) else { throw CloudConnection.failure("cloud_changed") }
                return item
            }
            let name = "OpenCommander-EntryCheck-" + UUID().uuidString + ".txt"
            let renamed = "OpenCommander-EntryMoved-" + UUID().uuidString + ".txt"
            let bytes = Data("OpenCommander owned Google entry proof: Prüfung, 2026-10-30\n".utf8)
            let source = root.appendingPathComponent("source.txt"), received = root.appendingPathComponent("received.txt")
            try bytes.write(to: source, options: .withoutOverwriting)
            var intent = ["profile": profile.id, "createdName": name, "renamedName": renamed, "phase": phase]
            func record(_ value: String) throws {
                phase = value; intent["phase"] = value
                try store.write(try JSONEncoder().encode(intent), name: "intent.json", maximum: 8192)
                intentWritten = true
            }
            try record("prepared")
            let before = try proof(name)
            guard before.entryExists == false else { throw CloudConnection.failure("cloud_changed") }
            intent["bindingSHA256"] = digest(Data(selected.identity.utf8))
            intent["storageNamespace"] = before.namespace
            intent["parentPathSHA256"] = digest(try JSONEncoder().encode(Array(before.components.dropLast())))
            try record("upload-intent")
            _ = try run("upload", name, local: source)
            let uploaded = try stat(name)
            intent["providerID"] = uploaded.ID
            let existing = try proof(name)
            guard existing.entryExists == true, try before.scopes(relative: "") == existing.scopes(relative: ""),
                  let objectID = uploaded.ID, objectID == existing.entryProviderID,
                  uploaded.Size == bytes.count else { throw CloudConnection.failure("cloud_changed") }
            phase = "checksum-agreement"
            let expectedDigest = digest(bytes)
            let hashes = (uploaded.Hashes ?? [:]).filter { $0.key.lowercased().replacingOccurrences(of: "-", with: "") == "sha256" }
            guard hashes.count == 1, hashes.values.first?.lowercased() == expectedDigest else {
                throw CloudConnection.failure("cloud_changed")
            }
            var verifiedProviderDigest = false
            _ = try selected.storageRoot(entryPath: "", get: { token, resource, query in
                if !verifiedProviderDigest {
                    let checksum = try get(token, "files/" + objectID,
                        [.init(name: "fields", value: "id,size,sha256Checksum,trashed")])
                    let item = try JSONSerialization.jsonObject(with: checksum) as? [String: Any]
                    guard item?["id"] as? String == objectID, item?["size"] as? String == String(bytes.count),
                          item?["sha256Checksum"] as? String == expectedDigest, item?["trashed"] as? Bool == false else {
                        throw CloudConnection.failure("cloud_changed")
                    }
                    verifiedProviderDigest = true
                }
                return try get(token, resource, query)
            }, check: check)
            guard verifiedProviderDigest else { throw CloudConnection.failure("cloud_changed") }
            print("PASS live Google file has matching local, rclone and direct API SHA-256 (rclone field \(hashes.keys.first ?? ""))")
            _ = try run("download", name, local: received)
            guard try Data(contentsOf: received) == bytes else { throw CloudConnection.failure("cloud_changed") }
            try record("verified-upload")
            print("PASS live Google entry: unique absent name becomes verified file with same physical claim and exact readback bytes")
            let destination = try proof(renamed)
            guard destination.entryExists == false else { throw CloudConnection.failure("cloud_changed") }
            try record("rename-intent")
            _ = try run("rename", name, target: renamed)
            let moved = try stat(renamed)
            let movedProof = try proof(renamed)
            guard moved.ID == uploaded.ID, movedProof.entryExists == true, try movedProof.scopes(relative: "") == destination.scopes(relative: "") else { throw CloudConnection.failure("cloud_changed") }
            let movedReadback = root.appendingPathComponent("renamed-readback.txt")
            _ = try run("download", renamed, local: movedReadback)
            guard try Data(contentsOf: movedReadback) == bytes else { throw CloudConnection.failure("cloud_changed") }
            try record("verified-rename")
            print("PASS live Google entry: actual rename preserves object identity, physical destination claim and exact bytes")
            guard try stat(renamed).ID == uploaded.ID else { throw CloudConnection.failure("cloud_changed") }
            try record("trash-intent")
            _ = try run("deletefile", renamed)
            var verifiedTrash = false
            _ = try selected.storageRoot(entryPath: "", get: { token, resource, query in
                if !verifiedTrash {
                    let response = try get(token, "files/" + uploaded.ID!, [.init(name: "fields", value: "id,trashed")])
                    let item = try JSONSerialization.jsonObject(with: response) as? [String: Any]
                    guard item?["id"] as? String == uploaded.ID, item?["trashed"] as? Bool == true else { throw CloudConnection.failure("cloud_changed") }
                    verifiedTrash = true
                }
                return try get(token, resource, query)
            }, check: check)
            guard verifiedTrash else { throw CloudConnection.failure("cloud_changed") }
            try record("verified-trash")
            try selected.commit(); lease = nil
            print("PASS live Google owned fixture is in provider Trash; saved-token rotation committed; local evidence retained")
        } catch {
            let issue = error as NSError
            let reason = issue.domain == "OpenCommander.Cloud" && issue.localizedDescription.range(of: #"^cloud_[a-z0-9_]+$"#, options: .regularExpression) != nil ? issue.localizedDescription : "sanitized-\(issue.code)"
            var commitFailed = false
            do { try lease?.commit() } catch { commitFailed = true }
            print("UNAVAILABLE live Google entry phase=\(phase); reason=\(reason); \(intentWritten ? "owned intent retained for reconciliation" : "no owned transfer started"); token-publication-failed=\(commitFailed)")
            exit(2)
        }
    }
}
