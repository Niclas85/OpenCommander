import Foundation
import CryptoKit

struct TestError: Error { let text: String }

@MainActor final class Backend {
    let root: URL
    let profile: CloudConnection
    var held = false
    var heldOperation = "upload"
    var callbacks: [String: (Data?, NSError?) -> Void] = [:]
    var mutations: [String] = []
    var afterUpload: (() throws -> Void)?
    var afterStorage: (() throws -> Void)?
    var afterRename: (() throws -> Void)?
    var afterCopy: ((URL) throws -> Void)?
    var afterMkdir: ((String) throws -> Void)?
    var afterDownload: ((String) throws -> Void)?
    var afterList: (() throws -> Void)?
    var listInNameOrder = false
    var exportNames = Set<String>()
    var exports = 0
    var listRequests = 0
    var downloadRequests = 0
    var storageEntryRequests = 0
    var afterExport: (() throws -> Void)?
    var account = "synthetic-account"
    var storageAliases: [CloudStorageRoot.Alias]?
    var storageNamespaceSeed = "owned-backend-root"
    var consistentFolderIDs = false
    var modifiedDates: [String: String] = [:]
    var clients = 0
    init(_ root: URL, kind: String = "drive", profile: CloudConnection? = nil) throws {
        self.root = root
        self.profile = profile ?? .init(name: "Synthetic " + kind, kind: kind, remote: "test", configPath: root.appendingPathComponent("NOT-A-REAL-CONFIG").path)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    var endpoint: String { "cloud:" + profile.id }
    func client() -> CloudFileClient {
        clients += 1
        return CloudFileClient(profile, transport: { [self] id, _, operation, path, target, local, completion in
            do {
                let fm = FileManager.default, source = root.appendingPathComponent(path)
                var data = Data()
                switch operation {
                case "storage", "storage-entry":
                    if operation == "storage-entry" { storageEntryRequests += 1 }
                    let prefix = profile.kind == "dropbox" ? "dropbox:" : "gdrive:"
                    let directoryPrefix = profile.kind == "dropbox" ? "id:owned-dir-" : "owned-dir-"
                    let entryPrefix = profile.kind == "dropbox" ? "id:owned-entry-" : "owned-entry-"
                    let ns = prefix + SHA256.hash(data: Data(storageNamespaceSeed.utf8)).map { String(format: "%02x", $0) }.joined()
                    var proof = CloudStorageRoot(configurationIdentity: account, namespace: ns, components: [], aliases: storageAliases)
                    proof.directoryProviderID = directoryPrefix + String(describing: try fm.attributesOfItem(atPath: root.path)[.systemFileNumber]!)
                    if operation == "storage-entry" {
                        let scopes = try proof.scopes(relative: path)
                        let components = path.split(separator: "/").map(String.init)
                        proof = .init(configurationIdentity: account, namespace: ns, components: components,
                            aliases: scopes.filter { $0.namespace != ns || $0.components != components }.map { .init(namespace: $0.namespace, components: $0.components, relative: []) })
                        if !path.isEmpty {
                            proof.entryExists = fm.fileExists(atPath: source.path)
                            proof.entryParentProviderID = directoryPrefix + String(describing: try fm.attributesOfItem(atPath: source.deletingLastPathComponent().path)[.systemFileNumber]!)
                            if proof.entryExists == true {
                                let attributes = try fm.attributesOfItem(atPath: source.path)
                                proof.entryIsDirectory = attributes[.type] as? FileAttributeType == .typeDirectory
                                let idPrefix = consistentFolderIDs && proof.entryIsDirectory == true ? directoryPrefix : entryPrefix
                                proof.entryProviderID = idPrefix + String(describing: attributes[.systemFileNumber]!)
                                if proof.entryIsDirectory == true { proof.directoryProviderID = proof.entryProviderID }
                            }
                        } else { proof.directoryProviderID = directoryPrefix + String(describing: try fm.attributesOfItem(atPath: root.path)[.systemFileNumber]!) }
                    }
                    try afterStorage?()
                    data = try JSONEncoder().encode(proof)
                case "list":
                    listRequests += 1
                    var entries = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
                    if listInNameOrder { entries.sort { $0.lastPathComponent < $1.lastPathComponent } }
                    let values = try entries.map { url -> [String: Any] in
                        let attributes = try fm.attributesOfItem(atPath: url.path)
                        let folder = attributes[.type] as? FileAttributeType == .typeDirectory
                        let bytes = folder ? Data() : try Data(contentsOf: url)
                        return ["Name": url.lastPathComponent, "Path": url.lastPathComponent, "Size": exportNames.contains(url.lastPathComponent) ? -1 : folder ? 0 : bytes.count,
                                "IsDir": folder, "ID": String(describing: attributes[.systemFileNumber]!),
                                "ModTime": modifiedDates[url.path] ?? "2026-10-28T10:00:00Z",
                                "Hashes": ["sha256": Data(SHA256.hash(data: bytes)).base64EncodedString()]]
                    }
                    data = try JSONSerialization.data(withJSONObject: values)
                    try afterList?()
                    if held && heldOperation == operation { callbacks[id] = completion; return }
                case "upload":
                    mutations.append("upload:" + path)
                    try fm.copyItem(at: local!, to: source)
                    try afterUpload?()
                    if held && heldOperation == operation { callbacks[id] = completion; return }
                case "download":
                    downloadRequests += 1
                    try fm.copyItem(at: source, to: local!)
                    try afterDownload?(path)
                    if held && heldOperation == operation && source.lastPathComponent.hasPrefix(".opencommander-") {
                        callbacks[id] = completion; return
                    }
                case "export": exports += 1; try fm.copyItem(at: source, to: local!); try afterExport?()
                case "rename":
                    mutations.append("rename:" + path + "->" + (target ?? ""))
                    try fm.moveItem(at: source, to: root.appendingPathComponent(target!))
                    try afterRename?()
                    if held && heldOperation == operation { callbacks[id] = completion; return }
                case "copy", "copytree":
                    mutations.append("copy:" + path + "->" + (target ?? ""))
                    let destination = root.appendingPathComponent(target!)
                    func copyMissing(from original: URL, to output: URL) throws {
                        guard fm.fileExists(atPath: output.path) else { try fm.copyItem(at: original, to: output); return }
                        if try original.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                            for child in try fm.contentsOfDirectory(at: original, includingPropertiesForKeys: nil) {
                                try copyMissing(from: child, to: output.appendingPathComponent(child.lastPathComponent))
                            }
                        } else if try Data(contentsOf: original) != Data(contentsOf: output) {
                            throw TestError(text: "immutable copy refused changed file")
                        }
                    }
                    if operation == "copytree" { try copyMissing(from: source, to: destination) }
                    else { try fm.copyItem(at: source, to: destination) }
                    try afterCopy?(destination)
                case "mkdir":
                    mutations.append("mkdir:" + path)
                    try fm.createDirectory(at: source, withIntermediateDirectories: false)
                    try afterMkdir?(path)
                default: throw TestError(text: "unexpected transport op " + operation)
                }
                completion(data, nil)
            } catch { completion(nil, error as NSError) }
        }, cancel: { [weak self] id in
            self?.callbacks.removeValue(forKey: id)?(nil, CancellationError() as NSError)
        }, configurationIdentity: { [weak self] in self?.account ?? "missing" })
    }
    func release() {
        let pending = callbacks; callbacks = [:]; held = false
        for callback in pending.values { callback(Data(), nil) }
    }
}
