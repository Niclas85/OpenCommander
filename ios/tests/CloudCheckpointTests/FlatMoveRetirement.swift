import Foundation

@MainActor enum FlatMoveRetirementQA {
    static func run() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-FlatMoveRetirement-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }

        for changesTarget in [false, true] {
            let folder = root.appendingPathComponent(changesTarget ? "ChangedTarget" : "UnchangedTarget")
            let source = try Backend(folder.appendingPathComponent("Source"), kind: "drive")
            let target = try Backend(folder.appendingPathComponent("Target"), kind: "dropbox")
            let name = "Own payload.txt"
            let bytes = Data("Cross-provider recovery proof\n".utf8)
            let original = source.root.appendingPathComponent(name)
            let destination = target.root.appendingPathComponent(name)
            try bytes.write(to: original)
            try bytes.write(to: destination)

            let from = source.client(), to = target.client()
            guard let item = try await from.children(of: nil).first,
                  let published = try await to.children(of: nil).first else {
                throw TestError(text: "The owned file was missing from a provider fixture")
            }
            let content = try await RemoteContent.snapshotAsync(original)
            let ownership = CloudUndoPayload(endpoint: to.clientID, account: try await to.accountIdentity(),
                kind: "remove", current: try PersistentOnlineUndo.object(to, item: published, content: content))
            let intent = try await PendingOnlineMove.prepare(from, item: item, content: content, uploaded: ownership,
                sourceLocation: "Drive:/" + name, destinationLocation: "Dropbox:/" + name,
                root: folder.appendingPathComponent("Journal"))
            source.listRequests = 0
            target.listRequests = 0
            source.downloadRequests = 0
            target.downloadRequests = 0

            if changesTarget {
                let retainedTarget = target.root.appendingPathComponent("Separately retained fixture.txt")
                var changedDuringRead = false
                target.afterDownload = { path in
                    guard path == name else { return }
                    target.afterDownload = nil
                    try fm.moveItem(at: destination, to: retainedTarget)
                    try bytes.write(to: destination)
                    changedDuringRead = true
                }
                do {
                    _ = try await PendingOnlineMove.resume(intent, client: from, targetClient: to)
                } catch {
                    guard changedDuringRead, source.mutations.isEmpty,
                          try Data(contentsOf: original) == bytes,
                          try Data(contentsOf: destination) == bytes,
                          try Data(contentsOf: retainedTarget) == bytes else { throw error }
                    print("PASS same-byte replacement during target read blocks source retirement")
                    continue
                }
                throw TestError(text: "Source retirement accepted a changed target identity")
            }

            let undo = try await PendingOnlineMove.resume(intent, client: from, targetClient: to)
            guard let recovery = try from.persistentPath(undo.sourceRestore?.recovery.id),
                  !fm.fileExists(atPath: original.path),
                  try Data(contentsOf: source.root.appendingPathComponent((recovery as NSString).lastPathComponent)) == bytes,
                  try Data(contentsOf: destination) == bytes else {
                throw TestError(text: "Move receipt or retained source bytes missing")
            }
            guard source.listRequests <= 23, target.listRequests <= 4,
                  source.downloadRequests == 6, target.downloadRequests == 2 else {
                throw TestError(text: "Flat retirement repeated listings or changed content readback coverage")
            }
            print("PASS flat cross-provider retirement preserves the Undo receipt within the listing budget")
        }
    }
}
