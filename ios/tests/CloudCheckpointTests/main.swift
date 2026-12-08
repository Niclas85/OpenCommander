import Foundation
import CryptoKit
import Darwin

@MainActor private func check(_ condition: @autoclosure () throws -> Bool, _ text: String) throws {
    if try !condition() { throw TestError(text: text) }
}
@MainActor private func wait(_ condition: () -> Bool) async throws {
    for _ in 0..<1000 { if condition() { return }; try await Task.sleep(nanoseconds: 10_000_000) }
    throw TestError(text: "timed out")
}
@MainActor private func reject(_ operation: () async throws -> Void, _ text: String) async throws {
    do { try await operation() } catch { return }; throw TestError(text: text)
}
@main private struct Main {
    @MainActor static func main() async {
        setbuf(stdout, nil)
        do {
            if CommandLine.arguments.count == 3, ["--nfs-download-only", "--nfs-download-replace"].contains(CommandLine.arguments[1]) {
                try await DownloadPublicationQA.runLoopbackDestination(URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true),
                    replace: CommandLine.arguments[1] == "--nfs-download-replace")
            } else if CommandLine.arguments.count == 5, ["--nfs-download-remount", "--nfs-download-tree-remount"].contains(CommandLine.arguments[1]),
                      ["resume", "cancel"].contains(CommandLine.arguments[3]),
                      ["seed", "offline", "remounted"].contains(CommandLine.arguments[4]) {
                try await DownloadPublicationQA.runLoopbackRemount(URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true),
                    action: CommandLine.arguments[3], phase: CommandLine.arguments[4],
                    directory: CommandLine.arguments[1] == "--nfs-download-tree-remount")
            } else if CommandLine.arguments.dropFirst() == ["--smb-images-only"] {
                try await DownloadPublicationQA.runSMBImages()
            } else if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--native-chunk-child" {
                try await NativeChunkQueueQA.child(URL(fileURLWithPath: CommandLine.arguments[2]))
            } else if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--native-tree-replacement-child", CommandLine.arguments[3] == "rollback" {
                try await NativeTreeReplacementQA.child(URL(fileURLWithPath: CommandLine.arguments[2]))
            } else if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--native-cross-directory-child", CommandLine.arguments[3] == "replacement" {
                try await NativeCrossDirectoryQA.child(URL(fileURLWithPath: CommandLine.arguments[2]))
            } else if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--native-directory-queue-child", ["copy", "replace", "cancel-copy", "cancel-replace"].contains(CommandLine.arguments[3]) {
                try await NativeCrossDirectoryQA.queueChild(URL(fileURLWithPath: CommandLine.arguments[2]), replacing: CommandLine.arguments[3].hasSuffix("replace"), cancelling: CommandLine.arguments[3].hasPrefix("cancel-"))
            } else if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--native-move-queue-child", CommandLine.arguments[3] == "retention" {
                try await NativeCrossDirectoryQA.moveQueueChild(URL(fileURLWithPath: CommandLine.arguments[2]))
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-replacement-only" {
                try await NativeReplacementQA.run()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-file-target-cancel-only" {
                try await NativeReplacementQA.crossFileCancellation()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-tree-replacement-only" {
                try await NativeTreeReplacementQA.run()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-cross-directory-only" {
                try await NativeCrossDirectoryQA.run()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-cross-directory-replacement-only" {
                try await NativeCrossDirectoryQA.runReplacing()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-cross-directory-copy-only" {
                try await NativeCrossDirectoryQA.runCopies()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-cross-directory-queue-only" {
                try await NativeCrossDirectoryQA.runQueuedCopies()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-cross-directory-move-queue-only" {
                try await NativeCrossDirectoryQA.runQueuedMoves()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-cross-directory-replacement-race-only" {
                try await NativeCrossDirectoryQA.runReplacing(only: ["old-child-substituted"])
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-tree-replacement-fault-only" {
                try await NativeTreeReplacementQA.run(only: ["undo-server-failure"])
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-tree-retirement-race-only" {
                try await NativeTreeReplacementQA.run(only: ["retirement-child-race"])
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-created-folder-undo-only" {
                try await NativeGraphQueueQA.createdFolderUndo()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-tree-source-retention-only" {
                try await NativeTreeReplacementQA.run(only: ["cross-source-target-substituted"])
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-tree-source-recovery-only" {
                try await NativeTreeReplacementQA.run(only: ["cross-source-recovery-substituted"])
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-tree-source-child-only" {
                try await NativeTreeReplacementQA.run(only: ["cross-source-child-substituted"])
            } else if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--native-tree-source-undo-only", ["child", "original", "version"].contains(CommandLine.arguments[2]) {
                let mode = CommandLine.arguments[2] == "version" ? "version-changed" : CommandLine.arguments[2] + "-substituted"
                try await NativeTreeReplacementQA.run(only: ["cross-source-undo-" + mode])
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-tree-large-only" {
                try await NativeChunkQueueQA.run()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-tree-queued-scaling-only" {
                try await NativeGraphQueueQA.queuedScaling()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-tree-late-race-only" {
                try await NativeGraphQueueQA.latePublicationRace()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-tree-scaling-only" {
                try await NativeGraphQueueQA.scaling()
            } else if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--native-tree-crash-child" {
                try await NativeGraphQueueQA.crashChild(URL(fileURLWithPath: CommandLine.arguments[2]), phase: CommandLine.arguments[3])
            } else if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--cross-copy-child" {
                try await CrossCopyCrashQA.child(URL(fileURLWithPath: CommandLine.arguments[2]))
            } else if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--provider-undo-child" {
                try await CrossCopyCrashQA.providerUndoChild(URL(fileURLWithPath: CommandLine.arguments[2]))
            } else if CommandLine.arguments.dropFirst() == ["--repeat-cross-transfer-only"] {
                try await CrossCopyCrashQA.repeatSelectedTransfer()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--cross-copy-only" {
                try await CrossCopyCrashQA.run()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--provider-undo-identity-only" {
                try await CrossCopyCrashQA.providerIdentity()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--file-move-cancel-only" {
                try await CrossCopyCrashQA.fileCancellation()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-file-cancel-only" {
                try await CrossCopyCrashQA.nativeFileCancellation()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--local-cloud-cancel-only" {
                try await CrossCopyCrashQA.localCloudCancellation()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-local-cancel-only" {
                try await NativeLocalCancelQA.run()
            } else if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--native-atomic-directory-child" {
                try await NativeAtomicDirectoryQA.child(URL(fileURLWithPath: CommandLine.arguments[2]), phase: CommandLine.arguments[3])
            } else if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--native-relocation-child" {
                try await NativeRelocationQA.child(URL(fileURLWithPath: CommandLine.arguments[2]), phase: CommandLine.arguments[3])
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-legacy-case-undo-only" {
                try await NativeRelocationQA.legacyCaseUndo()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-case-rename-only" {
                try await NativeRelocationQA.runCaseRenames()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-file-relocation-only" {
                try await NativeRelocationQA.runFiles()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-relocation-only" {
                try await NativeRelocationQA.run()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-offline-cancel-only" {
                try await NativeRelocationQA.offlineCancel()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-atomic-scaling-only" {
                try await NativeAtomicDirectoryQA.scaling()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-atomic-directory-only" {
                try await NativeAtomicDirectoryQA.run()
            } else if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--native-native-directory-child" {
                try await NativeNativeDirectoryQA.child(URL(fileURLWithPath: CommandLine.arguments[2]))
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-native-directory-only" {
                try await NativeNativeDirectoryQA.run()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-move-target-cancel-only" {
                try await NativeCrossDirectoryQA.runQueuedMoves(only: ["cancel-published", "replace-cancel-published", "replace-cancel-upload"])
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-target-cancel-only" {
                try await NativeCrossDirectoryQA.runQueuedCopies(only: ["queue-cancel-published", "queue-replace-cancel-published", "queue-replace-cancel-partial", "queue-cancel-foreign-child", "queue-replace-cancel-foreign-child", "queue-cancel-source-removed", "queue-cancel-process-kill", "queue-replace-cancel-process-kill"])
            } else if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--native-source-provider-child" {
                try await NativeSourceProviderDirectoryQA.child(URL(fileURLWithPath: CommandLine.arguments[2]))
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-source-provider-read-race-only" {
                try await NativeSourceProviderDirectoryQA.retainedReadRace()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-source-provider-scaling-only" {
                try await NativeSourceProviderDirectoryQA.scaling()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-source-provider-only" {
                try await NativeSourceProviderDirectoryQA.run()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--provider-local-process-only" {
                try await ProviderDirectoryProcessQA.run(localOnly: true)
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--provider-local-replay-only" {
                try await ProviderLocalDirectoryQA.replay()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--provider-local-directory-cancel-only" {
                try await ProviderLocalDirectoryCancellationQA.run()
            } else if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--provider-local-undo-child" {
                try await ProviderLocalDirectoryCancellationQA.undoChild(
                    URL(fileURLWithPath: CommandLine.arguments[2]), phase: CommandLine.arguments[3])
            } else if CommandLine.arguments.dropFirst() == ["--repeat-local-upload-only"] {
                try await ProviderLocalDirectoryQA.repeatSelectedUpload()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--provider-local-directory-only" {
                try await ProviderLocalDirectoryQA.run()
            } else if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--provider-directory-process-child" {
                try await ProviderDirectoryProcessQA.child(URL(fileURLWithPath: CommandLine.arguments[2]))
            } else if CommandLine.arguments.dropFirst() == ["--provider-directory-cross-cancel-only"] {
                try await ProviderDirectoryProcessQA.runCrossCancellation()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--provider-directory-process-only" {
                try await ProviderDirectoryProcessQA.run()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--provider-replacement-cancel-only" {
                try await ProviderReplacementCancellationQA.run()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--provider-directory-replacement-only" {
                try await ProviderDirectoryMoveQA.replacement()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--provider-directory-move-only" {
                try await ProviderDirectoryMoveQA.run()
            } else if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--provider-directory-child" {
                try await ProviderDirectoryCopyQA.child(URL(fileURLWithPath: CommandLine.arguments[2]))
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--provider-directory-copy-only" {
                try await ProviderDirectoryCopyQA.run()
            } else if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--access-child" {
                try LocalMoveAccessQA.child(CommandLine.arguments[2])
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--access-only" {
                try await LocalMoveAccessQA.run()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--download-partial-cancel-only" {
                try await DownloadPublicationQA.cancelExclusivePartialCopies()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--download-smb-partial-cancel-only" {
                try await DownloadPublicationQA.cancelExclusivePartialCopies(onSMB: true)
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--download-cancel-only" {
                try await DownloadPublicationQA.cancelPublishedCopies()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--download-reading-receipt-only" {
                try await DownloadPublicationQA.recoveredFolderReadingProgress()
            } else if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--download-reading-receipt-child",
                      ["retain", "restore"].contains(CommandLine.arguments[3]) {
                try await DownloadPublicationQA.readingReceiptChild(URL(fileURLWithPath: CommandLine.arguments[2]), phase: CommandLine.arguments[3])
            } else if CommandLine.arguments.dropFirst() == ["--provider-download-undo-only"] {
                try await DownloadPublicationQA.providerMoveUndoAfterRestore()
            } else if CommandLine.arguments.count == 4,
                      ["--download-ntfs-image-only", "--download-exfat-image-only"].contains(CommandLine.arguments[1]) {
                try await DownloadPublicationQA.removableImageRemount(URL.nativeFileURL(CommandLine.arguments[2], isDirectory: true),
                    device: CommandLine.arguments[3], exFAT: CommandLine.arguments[1] == "--download-exfat-image-only")
            } else if CommandLine.arguments.count == 3,
                      ["--download-legacy-ntfs-only", "--download-legacy-exfat-only"].contains(CommandLine.arguments[1]) {
                try await DownloadPublicationQA.legacyRemovableImage(URL.nativeFileURL(CommandLine.arguments[2], isDirectory: true),
                    exFAT: CommandLine.arguments[1] == "--download-legacy-exfat-only")
            } else if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--download-ntfs-move-only" {
                try await DownloadPublicationQA.ntfsMoveSourceSafety(URL.nativeFileURL(CommandLine.arguments[2], isDirectory: true))
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--download-only" {
                try await DownloadPublicationQA.run()
            } else if CommandLine.arguments.dropFirst() == ["--repeat-download-only"] {
                try await DownloadPublicationQA.repeatSelectedDownload()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--download-admission-only" {
                try await DownloadPublicationQA.admissionRejectsReplacedTarget()
            } else if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--download-child" {
                try await DownloadPublicationQA.child(URL(fileURLWithPath: CommandLine.arguments[2]), phase: CommandLine.arguments[3])
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--storage-identity-only" {
                try await run(identityOnly: true)
            } else if CommandLine.arguments.dropFirst() == ["--google-relocation-only"] {
                try await GoogleRelocationQA.run()
            } else if CommandLine.arguments.dropFirst() == ["--provider-relocation-only"] || CommandLine.arguments.dropFirst() == ["--dropbox-relocation-only"] {
                try await ProviderRelocationQA.run()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-graph-only" {
                try await NativeGraphQueueQA.run()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--native-graph-keep-both-only" {
                try await NativeGraphQueueQA.keepBothRace()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--checkpoint-only" {
                try await run(); try await NativeGraphQueueQA.run(); try await NativeReplacementQA.run(); try await NativeTreeReplacementQA.run(); try await NativeCrossDirectoryQA.run(); try await CrossCopyCrashQA.run()
            } else if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--session-only" {
                try await run(sessionOnly: true)
            } else {
                try await GoogleRelocationQA.run()
                try await ProviderRelocationQA.run()
                try await NativeGraphQueueQA.createdFolderUndo()
                try await run(); try await NativeGraphQueueQA.run(); try await NativeReplacementQA.run(); try await NativeTreeReplacementQA.run(); try await NativeCrossDirectoryQA.run(); try await CrossCopyCrashQA.run(); try await DownloadPublicationQA.run(); try await ProviderDirectoryCopyQA.run(); try await ProviderDirectoryMoveQA.run(); try await ProviderDirectoryMoveQA.replacement(); try await ProviderReplacementCancellationQA.run(); try await ProviderDirectoryProcessQA.run(); try await ProviderLocalDirectoryQA.run(); try await ProviderLocalDirectoryQA.replay(); try await ProviderLocalDirectoryCancellationQA.run(); try await NativeSourceProviderDirectoryQA.run(); try await NativeNativeDirectoryQA.run(); try await NativeAtomicDirectoryQA.run(); try await NativeRelocationQA.run(); try await NativeRelocationQA.runFiles(); try await NativeRelocationQA.runCaseRenames(); try await NativeRelocationQA.legacyCaseUndo() }
        }
        catch { fputs("FAIL \(error)\n", stderr); exit(1) }
    }
    @MainActor static func run(identityOnly: Bool = false, sessionOnly: Bool = false) async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-CloudCheckpoints-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        print("CLOUD_CHECKPOINT_FIXTURE \(root.path)")
        let first = try Backend(root.appendingPathComponent("first")), second = try Backend(root.appendingPathComponent("second"), kind: "dropbox")
        let local = root.appendingPathComponent("local")
        try fm.createDirectory(at: local, withIntermediateDirectories: false)
        var roots = CloudTransferCheckpoints.Roots()
        roots.uploads = root.appendingPathComponent("uploads"); roots.replacements = root.appendingPathComponent("replacements")
        roots.crossMoves = root.appendingPathComponent("cross"); roots.onlineMoves = root.appendingPathComponent("online")
        roots.localMoves = root.appendingPathComponent("moves")
        let factory: CloudTransferCheckpoints.ClientFactory = { endpoint in
            if endpoint == first.endpoint { return first.client() }
            if endpoint == second.endpoint { return second.client() }
            throw TestError(text: "unknown synthetic endpoint")
        }
        let adapter = CloudTransferCheckpoints(roots: roots, client: factory, reservation: { binding, path, writing in
            [.init(namespace: binding.endpoint + ":" + binding.account,
                  components: path?.split(separator: "/").map(String.init) ?? [], writing: writing)]
        })
        func queue(_ name: String, limit: Int = 2) throws -> CloudTransferQueue {
            try .init(directory: root.appendingPathComponent("queue-" + name), limit: limit,
                      validateBindings: adapter.validateBindings, execute: adapter.execute)
        }
        func file(_ name: String, _ bytes: String) throws -> URL {
            let url = local.appendingPathComponent(name); try Data(bytes.utf8).write(to: url); return url
        }
        var count = 0
        func pass(_ text: String) { count += 1; print("PASS " + text) }
        do {
            let namespace = "gdrive:" + SHA256.hash(data: Data("owned-storage-root".utf8)).map { String(format: "%02x", $0) }.joined()
            let base = CloudConnection(name: "Owned Google root", kind: "drive", remote: "root", configPath: root.appendingPathComponent("NO-REAL-CONFIG").path)
            var alias = base; alias.id = UUID().uuidString; alias.name = "Owned Google folder"; alias.root = "Projects"
            var changed = false, returnedBinding = "owned-binding", returnedNamespace = namespace
            var returnedAliases: [CloudStorageRoot.Alias]?, omitDirectoryAuthority = false
            var identityReads = 0, providerRequests = 0
            let factory = CommanderTransferClientFactory(clouds: { [base, alias] }, remotes: { [] }, nativeID: { "" }, cloudBrowser: { profile in
                CloudFileClient(profile, transport: { _, _, operation, path, destination, local, completion in
                    providerRequests += 1
                    do {
                        guard (operation == "storage" && path.isEmpty) || operation == "storage-entry", destination == nil, local == nil else { throw TestError(text: "Unexpected root-resolution side effect") }
                        var proof = CloudStorageRoot(configurationIdentity: returnedBinding, namespace: returnedNamespace,
                                                     components: profile.id == alias.id ? ["Projects"] : [], aliases: returnedAliases)
                        proof.directoryProviderID = profile.id == alias.id ? "owned-projects" : "owned-root"
                        if operation == "storage-entry" {
                            let scopes = try proof.scopes(relative: path)
                            let components = proof.components + path.split(separator: "/").map(String.init)
                            proof = .init(configurationIdentity: returnedBinding, namespace: returnedNamespace, components: components,
                                aliases: scopes.filter { $0.namespace != returnedNamespace || $0.components != components }.map { .init(namespace: $0.namespace, components: $0.components, relative: []) })
                            if !path.isEmpty {
                                proof.entryExists = true; proof.entryProviderID = "owned-entry"; proof.entryParentProviderID = "owned-parent"; proof.entryIsDirectory = false
                            } else { proof.directoryProviderID = profile.id == alias.id ? "owned-projects" : "owned-root" }
                        }
                        if omitDirectoryAuthority { proof.directoryProviderID = nil }
                        completion(try JSONEncoder().encode(proof), nil)
                    } catch { completion(nil, error as NSError) }
                }, cancel: { _ in }, configurationIdentity: {
                    identityReads += 1
                    return changed ? "changed-binding" : "owned-binding"
                })
            })
            let rootBinding = CloudTransferQueue.Binding(endpoint: "cloud:" + base.id, account: "cloud:" + base.id + ":owned-binding")
            let aliasBinding = CloudTransferQueue.Binding(endpoint: "cloud:" + alias.id, account: "cloud:" + alias.id + ":owned-binding")
            let parent = try await factory.googleReservation(rootBinding, path: "/Projects", writing: true)
            let child = try await factory.googleReservation(aliasBinding, path: "/Report.txt", writing: false)
            let sibling = try await factory.googleReservation(rootBinding, path: "/Other", writing: true)
            let wholeStorage = try await factory.googleReservation(aliasBinding, path: nil, writing: true)
            try check(parent.conflicts(child) && !sibling.conflicts(child) && wholeStorage.conflicts(sibling), "Canonical alias or nil-root reservation incorrect")
            try check(identityReads == 8 && providerRequests == 4, "Each reservation must bracket exactly one provider lookup with two configuration reads")
            omitDirectoryAuthority = true
            try await reject({ _ = try await factory.googleReservation(rootBinding, path: "", writing: true) }, "Missing configured directory authority accepted")
            try await reject({ _ = try await factory.googleReservation(aliasBinding, path: nil, writing: true) }, "Broad configured root without directory authority accepted")
            omitDirectoryAuthority = false
            try await reject({ _ = try await factory.googleReservation(rootBinding, path: "/../bad", writing: true) }, "Unsafe relative reservation accepted")
            let beforeRefusal = providerRequests
            try await reject({ _ = try await factory.googleReservation(.init(endpoint: rootBinding.endpoint, account: "other-account"), path: nil, writing: true) }, "Wrong account reservation accepted")
            try check(providerRequests == beforeRefusal, "Wrong account reached the provider")
            returnedBinding = "other-binding"
            try await reject({ _ = try await factory.googleReservation(rootBinding, path: nil, writing: true) }, "Root proof from another binding accepted")
            returnedBinding = "owned-binding"; returnedNamespace = "profile:" + base.id
            try await reject({ _ = try await factory.googleReservation(rootBinding, path: nil, writing: true) }, "Profile UUID accepted as provider storage")
            returnedNamespace = "onedrive:" + String(repeating: "a", count: 64)
            try await reject({ _ = try await factory.storageReservation(rootBinding, path: nil, writing: true) }, "Google accepted another provider's root")
            returnedNamespace = namespace; changed = true
            try await reject({ _ = try await factory.googleReservation(rootBinding, path: nil, writing: true) }, "Changed account reservation accepted")
            pass("Google canonical storage reservations bind current account, merge root aliases, preserve sibling concurrency and refuse unsafe/unproven identities")
            changed = false
            let physical = "gdrive:" + String(repeating: "b", count: 64)
            returnedAliases = [.init(namespace: physical, components: [], relative: ["Shared"])]
            let scopes = try await factory.storageReservations(rootBinding, path: "/Shared/Proof.txt", writing: true)
            try check(scopes.count == 2 && scopes.contains { $0.namespace == physical && $0.components == ["Proof.txt"] }, "Factory dropped secondary physical alias")
            try await reject({ _ = try await factory.storageReservation(rootBinding, path: "/Shared/Proof.txt", writing: true) }, "Single-scope API silently dropped an alias")
            let all = try await factory.storageReservations(rootBinding, path: nil, writing: true)
            try check(all.count == 2 && all.allSatisfy { $0.components.isEmpty }, "Opaque request dropped mounted storage")
            pass("multi-storage factory retains every alias and legacy single-scope API refuses lossy conversion")
        }
        do {
            let profile = CloudConnection(name: "Owned OneDrive storage", kind: "onedrive", remote: "fixture", configPath: root.appendingPathComponent("NO-REAL-CONFIG").path)
            let proof = try OneDriveStorageResolver.makeRoot(configurationIdentity: "owned-ms-binding", driveID: "b!OwnedDrive_42", components: ["Projects"], directoryProviderID: "owned-projects")
            let factory = CommanderTransferClientFactory(clouds: { [profile] }, remotes: { [] }, nativeID: { "" }, cloudBrowser: { profile in
                CloudFileClient(profile, transport: { _, _, operation, path, destination, local, completion in
                    do {
                        guard destination == nil, local == nil else { throw TestError(text: "Unexpected Microsoft root side effect") }
                        var value = proof
                        if operation == "storage-entry", path == "Report.txt" {
                            value = try OneDriveStorageResolver.makeRoot(configurationIdentity: "owned-ms-binding", driveID: "b!OwnedDrive_42", components: ["Projects", "Report.txt"])
                            value.entryExists = false; value.entryParentProviderID = "owned-projects"
                        } else { guard operation == "storage", path.isEmpty else { throw TestError(text: "Unexpected Microsoft metadata lookup") } }
                        completion(try JSONEncoder().encode(value), nil)
                    } catch { completion(nil, error as NSError) }
                }, cancel: { _ in }, configurationIdentity: { "owned-ms-binding" })
            })
            let binding = CloudTransferQueue.Binding(endpoint: "cloud:" + profile.id, account: "cloud:" + profile.id + ":owned-ms-binding")
            let access = try await factory.storageReservation(binding, path: "/Report.txt", writing: true)
            let native = try OneDriveStorageResolver.makeRoot(configurationIdentity: "native-login", driveID: "b!OwnedDrive_42", components: [])
            try check(access.namespace == native.namespace && access.components == ["Projects", "Report.txt"], "Native/configured namespace or canonical prefix mismatch")
            let whole = try await factory.storageReservation(binding, path: nil, writing: false)
            try check(whole.conflicts(access), "Unknown path did not reserve actual whole Microsoft storage")
            pass("configured OneDrive canonical reservations match native Microsoft drive identity and preserve canonical root prefix")
        }
        do {
            let namespace = "gdrive:" + String(repeating: "a", count: 64)
            let profile = CloudConnection(name: "Owned identity race", kind: "drive", remote: "root", configPath: root.appendingPathComponent("NO-REAL-CONFIG").path)
            var identity = "before"
            let client = CloudFileClient(profile, transport: { _, _, _, _, _, _, completion in
                let proof = CloudStorageRoot(configurationIdentity: "before", namespace: namespace, components: [])
                identity = "after"
                completion(try! JSONEncoder().encode(proof), nil)
            }, cancel: { _ in }, configurationIdentity: { identity })
            try await reject({ _ = try await client.storageRoot() }, "Account changed during storage resolution accepted")
            let large = CloudFileClient(profile, transport: { _, _, _, _, _, _, completion in
                completion(Data(repeating: 0, count: 512 * 1024 + 1), nil)
            }, cancel: { _ in }, configurationIdentity: { "owned" })
            try await reject({ _ = try await large.storageRoot() }, "Oversized root proof accepted")
            pass("storage response account race and oversized proof refuse before queue admission")
        }
        do {
            let profile = CloudConnection(name: "Owned cancelled root", kind: "drive", remote: "root", configPath: root.appendingPathComponent("NO-REAL-CONFIG").path)
            var pending: (String, (Data?, NSError?) -> Void)?
            var cancellations = 0
            let client = CloudFileClient(profile, transport: { id, _, _, _, _, _, completion in pending = (id, completion) }, cancel: { id in
                Task { @MainActor in
                    guard let request = pending, request.0 == id else { return }
                    pending = nil; cancellations += 1; request.1(nil, URLError(.cancelled) as NSError)
                }
            }, configurationIdentity: { "owned" })
            let task = Task { try await client.storageRoot() }
            try await wait { pending != nil }
            task.cancel()
            try await reject({ _ = try await task.value }, "Cancelled storage request reported success")
            try check(cancellations == 1 && pending == nil, "Cancellation lost or duplicated root request ownership")
            pass("cancelled storage resolution cancels its exact independent request and never reports success")
        }
        do {
            let profile = CloudConnection(name: "Owned exact entry", kind: "drive", remote: "entry", root: "Configured", configPath: root.appendingPathComponent("NO-REAL-CONFIG").path)
            var identity = "owned-entry", requests = 0, swap = false
            let client = CloudFileClient(profile, transport: { _, connection, operation, path, destination, local, completion in
                do {
                    requests += 1
                    let decoded = try JSONDecoder().decode(CloudConnection.self, from: connection)
                    try check(decoded == profile && operation == "storage-entry" && path == "Reports/Proof.txt" && destination == nil && local == nil, "Entry transport altered configured root or handed off a mutation")
                    var proof = CloudStorageRoot(configurationIdentity: identity, namespace: "gdrive:" + String(repeating: "f", count: 64), components: ["Configured", "Reports", "Proof.txt"])
                    proof.entryExists = true
                    proof.entryProviderID = "owned-file"; proof.entryParentProviderID = "owned-parent"; proof.entryIsDirectory = false
                    if swap { identity = "changed-account" }
                    completion(try JSONEncoder().encode(proof), nil)
                } catch { completion(nil, error as NSError) }
            }, cancel: { _ in }, configurationIdentity: { identity })
            let proof = try await client.storageEntry("Reports/Proof.txt")
            try check(proof.components == ["Configured", "Reports", "Proof.txt"] && requests == 1, "Entry proof lost physical path or issued extra request")
            for bad in ["/Reports/Proof.txt", "../Proof.txt", "Reports//Proof.txt"] {
                try await reject({ _ = try await client.storageEntry(bad) }, "Invalid entry path reached bridge")
            }
            try check(requests == 1, "Unsafe entry path invoked native bridge")
            swap = true
            try await reject({ _ = try await client.storageEntry("Reports/Proof.txt") }, "Account changed while resolving entry")
            pass("actual entry client hands raw path to fixed metadata operation, preserves profile prefix/account proof and rejects traversal/account race before admission")
        }
        if identityOnly {
            print("PASS CLOUD_STORAGE_CLIENT_TOTAL \(count); injected transport only; no provider login or transfer")
            return
        }
        func upload(_ name: String, _ text: String, move: Bool = false) async throws -> PendingCloudUpload.Job {
            let source = try file(name, text), client = first.client()
            return try await PendingCloudUpload.prepare(source, source: source.path, client: client, parent: nil,
                account: client.accountIdentity(), moveOriginal: move ? source : nil,
                moveDestination: move ? "Synthetic:/" + name : nil, root: roots.uploads)
        }
        do {
            let directory = root.appendingPathComponent("owned-session"), history = try CommanderHistoryStore(directory: root.appendingPathComponent("session-history"))
            let commit: (UUID, [OperationType]) throws -> Void = { key, records in _ = try history.acceptCloud(id: key, operations: records) }
            var session: CommanderCloudTransferSession? = try .init(directory: directory, checkpoints: adapter, history: commit)
            let job = try await upload("SessionRestart.txt", "durable session original")
            first.held = true
            let id = try await session!.admit(.upload(job))
            try await wait { first.callbacks.count == 1 }
            let staged = PendingCloudUpload.folder(job, root: roots.uploads).appendingPathComponent("data")
            try check(session!.queue.conflictsLocal(writing: [staged]) && !session!.queue.conflictsLocal(reading: [staged]), "Foreground local conflict ignored staged cloud read or blocked shared reads")
            try check(!session!.queue.conflictsLocal(writing: [local.appendingPathComponent("Independent.txt")]), "Unrelated foreground local path blocked")
            let repeated = try await session!.admit(.upload(job))
            try check(repeated == id && session!.queue.snapshot().count == 1 && session!.owns(job.id), "UI retry duplicated active cloud admission")
            try session!.queue.control(id, .pause)
            try await wait { session!.queue.snapshot()[0].state == .paused }
            try check(session!.queue.conflictsLocal(writing: [staged]), "Pause lost local recovery reservation")
            session = nil
            session = try .init(directory: directory, checkpoints: adapter, history: commit)
            session!.refresh()
            try check(session!.queue.snapshot()[0].state == .paused && session!.owns(job.id), "Reopen automatically resumed or lost journal ownership")
            try check(session!.blocksForegroundMutation, "Paused ownership allowed an unclaimed foreground cloud mutation")
            first.held = false
            let resumed = try await session!.admit(.upload(job))
            try check(resumed == id, "Explicit UI retry lost stable card identity")
            try await wait { session!.queue.snapshot()[0].historyCommitted == true }
            try check(try history.snapshot().history.count == 1 && Data(contentsOf: first.root.appendingPathComponent(job.name)) == Data("durable session original".utf8), "Session completion lost exact bytes/History")
            try check(!fm.fileExists(atPath: PendingCloudUpload.folder(job, root: roots.uploads).path), "Session acknowledged before journal cleanup")
            try check(!session!.blocksForegroundMutation, "Acknowledged completion permanently blocked foreground work")
            try session!.queue.forgetCompleted()
            try check(!session!.owns(job.id), "Removed card retained stale journal ownership")
            session = nil
            pass("application-lifetime cloud session preserves paused ownership and stable UI retry across reopen; actual upload verifies bytes, deduplicates History and cleans journal before card removal")
        }
        do {
            let directory = root.appendingPathComponent("failed-session-history"), history = try CommanderHistoryStore(directory: root.appendingPathComponent("session-history-retry"))
            var failures = 0
            var session: CommanderCloudTransferSession? = try .init(directory: directory, checkpoints: adapter, history: { _, _ in throw POSIXError(.ENOSPC) })
            session!.completionFailed = { _ in failures += 1 }
            let job = try await upload("SessionHistoryFailure.txt", "verified once")
            let id = try await session!.admit(.upload(job))
            try await wait { failures == 1 }
            try check(session!.queue.snapshot()[0].state == .completed && !session!.queue.snapshot()[0].canForget, "Session History failure lost verified receipt ownership")
            try check(session!.blocksForegroundMutation, "Completed but unacknowledged receipt allowed a legacy foreground mutation")
            let mutations = first.mutations.count
            session = nil
            session = try .init(directory: directory, checkpoints: adapter, history: { key, records in _ = try history.acceptCloud(id: key, operations: records) })
            session!.refresh()
            try await wait { session!.queue.snapshot()[0].historyCommitted == true }
            try check(session!.queue.snapshot()[0].id == id && first.mutations.count == mutations, "Reopened completion replayed provider or changed card ID")
            try check(try history.snapshot().history.count == 1 && !fm.fileExists(atPath: PendingCloudUpload.folder(job, root: roots.uploads).path), "Reopened completion lost History or journal cleanup")
            try check(!session!.blocksForegroundMutation, "History/cleanup retry failed to release foreground guard")
            session = nil
            pass("application session reopens verified completion after History ENOSPC and finishes History/cleanup without replaying provider mutation")
        }
        do {
            let coordinator = CommanderTransferCoordinator(limit: 2)
            let localQueue = DurableTransferQueue(directory: root.appendingPathComponent("session-local-queue"), coordinator: coordinator)
            var localJobs: [DurableTransferQueue.Job] = []
            localQueue.changed = { jobs, _, _ in Task { @MainActor in localJobs = jobs } }
            let history = try CommanderHistoryStore(directory: root.appendingPathComponent("session-coordinated-history"))
            var failHistory = true, failures = 0
            let session = try CommanderCloudTransferSession(directory: root.appendingPathComponent("session-coordinated"), checkpoints: adapter,
                coordinator: coordinator, history: { key, records in
                    if failHistory { throw POSIXError(.ENOSPC) }
                    _ = try history.acceptCloud(id: key, operations: records)
                })
            session.completionFailed = { _ in failures += 1 }
            let job = try await upload("CoordinatedMove.txt", "held completed move", move: true)
            let id = try await session.admit(.upload(job))
            try await wait { failures == 1 }
            let input = try file("LaterInput.txt", "independent worker after cleanup"), target = local.appendingPathComponent("LaterTarget.txt")
            localQueue.enqueue(source: input, destination: target)
            try await wait { localJobs.count == 1 }
            try check(localJobs[0].state == .queued && coordinator.activeCount == 0 && !fm.fileExists(atPath: target.path), "Verified completion lost its claim before History/cleanup")
            try check(session.queue.conflictsLocal(writing: [target]), "Completed unacknowledged move lost foreground path reservation")
            let mutations = first.mutations.count
            failHistory = false
            session.finalizeCompletions()
            session.finalizeCompletions()
            try await wait { localJobs.first?.state == .completed && session.queue.snapshot()[0].historyCommitted == true }
            try check(try Data(contentsOf: target) == Data("independent worker after cleanup".utf8), "Released local worker produced wrong bytes")
            try check(try history.snapshot().history.count == 1 && session.queue.snapshot()[0].id == id &&
                      first.mutations.count == mutations, "History retry duplicated the receipt or replayed the provider operation")
            pass("explicit History retry commits the same completed move once without provider replay; the reservation releases the waiting local copy")
        }
        if sessionOnly { print("PASS CLOUD_SESSION_TOTAL 3 plus \(count - 3) storage-client groups; actual Pending upload executors, own files, no network/accounts"); return }
        do {
            let backend = try Backend(root.appendingPathComponent("listed-tree"))
            let folder = backend.root.appendingPathComponent("Folder")
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            let bytes = Data("owned test content".utf8)
            let leaf = folder.appendingPathComponent("First.txt")
            try bytes.write(to: leaf)
            try bytes.write(to: folder.appendingPathComponent("Second.txt"))
            let client = backend.client()
            let item = try await client.toolChildren(of: nil)[0]
            let reads = backend.listRequests
            let copy = try await client.downloadTree(item)
            defer { try? fm.removeItem(at: copy.deletingLastPathComponent()) }
            try check(backend.listRequests - reads == 3, "Two listed files need one shared pre-read listing and one post-read check each")
            try check(Data(contentsOf: copy.appendingPathComponent("First.txt")) == bytes &&
                      Data(contentsOf: copy.appendingPathComponent("Second.txt")) == bytes, "Listed tree changed file content")
            backend.afterList = {
                backend.afterList = nil
                try fm.moveItem(at: leaf, to: backend.root.appendingPathComponent("Original.txt"))
                try bytes.write(to: leaf)
            }
            try await reject({
                let unexpected = try await client.downloadTree(item)
                try? fm.removeItem(at: unexpected.deletingLastPathComponent())
            }, "Same-byte provider object substituted after the listing was accepted")
            try check(backend.mutations.isEmpty, "A tree read changed the remote fixture")
            pass("recursive cloud download reuses the initial listing, verifies every leaf and rejects same-byte object substitution")
        }
        do {
            let initial = HistoryFailure(CloudConnection.failure("transfer_paths_busy"))
            let saved = try JSONEncoder().encode(initial)
            let restored = try JSONDecoder().decode(HistoryFailure.self, from: saved)
            let language = L10n.currentLanguage
            defer { L10n.currentLanguage = language }
            for code in ["de", "en"] {
                L10n.currentLanguage = code
                try check(restored.message == L10n.get("transfer_paths_busy"), "Persisted queue conflict lost its current-language explanation")
            }
            let unsafe = HistoryFailure(CloudConnection.failure("transfer_paths_busy/private/credential"))
            try check(unsafe.providerKey == nil && !String(decoding: try JSONEncoder().encode(unsafe), as: UTF8.self).contains("credential"),
                      "Known conflict key accepted arbitrary private provider text")
            pass("guarded recursive fallback preserves localized busy reason across Codable/language change; arbitrary private error text is not persisted")
        }
        do {
            let remote = try Backend(root.appendingPathComponent("DirectoryAuthorityBackend"))
            let factory = CommanderTransferClientFactory(clouds: { [remote.profile] }, remotes: { [] }, nativeID: { "" }, cloudBrowser: { _ in remote.client() })
            let bound = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
            let original = try file("BoundParent.txt", "unchanged local source")
            let job = try await PendingCloudUpload.prepare(original, source: original.path, client: remote.client(), parent: nil,
                account: remote.client().accountIdentity(), root: roots.uploads)
            let request = try await bound.request(.upload(job))
            try check(request.remote.count == 1 && request.remote[0].parentProviderID != nil,
                      "Missing provider parent identity at actual factory admission")
            let queueRoot = root.appendingPathComponent("queue-directory-authority")
            var q: CloudTransferQueue? = try .init(directory: queueRoot, validateBindings: bound.validateBindings, execute: bound.execute)
            let id = try q!.enqueue(request)
            try q!.control(id, .pause)
            try await wait { q!.snapshot()[0].state == .paused }
            try check(remote.mutations.isEmpty, "Paused directory fixture mutated provider")
            q = nil
            let retained = root.appendingPathComponent("OriginalDirectoryAuthorityBackend")
            try fm.moveItem(at: remote.root, to: retained)
            try fm.createDirectory(at: remote.root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let changed = try await bound.request(.upload(job))
            try check(changed.remote[0].components == request.remote[0].components && changed.remote[0].namespace == request.remote[0].namespace &&
                changed.remote[0].parentProviderID != request.remote[0].parentProviderID,
                "Equal path hid the replaced provider parent")
            q = try .init(directory: queueRoot, validateBindings: bound.validateBindings, execute: bound.execute)
            try q!.resume(id)
            try await wait { q!.snapshot()[0].state == .failed }
            try check(remote.mutations.isEmpty && (try q!.result(id)) == nil && Data(contentsOf: original) == Data("unchanged local source".utf8),
                      "Reopened job wrote into substituted provider parent")
            try fm.removeItem(at: remote.root) // Exact newly created empty own test directory only.
            try fm.moveItem(at: retained, to: remote.root)
            try q!.resume(id)
            try await wait { q!.snapshot()[0].state == .completed }
            try await bound.commitCompleted(q!, id: id) { _, _ in }
            try check(q!.snapshot()[0].id == id && Data(contentsOf: remote.root.appendingPathComponent(job.name)) == Data("unchanged local source".utf8),
                      "Original provider parent retry lost identity or exact bytes")
            pass("actual factory persists provider parent ID across pause/reopen; equal-name directory replacement refuses with zero mutations, restoring exact parent permits same-job retry")
        }
        for mode in ["copy", "move", "replacing-move"] {
            let remote = try Backend(root.appendingPathComponent("MidWriteDirectory-" + mode))
            let factory = CommanderTransferClientFactory(clouds: { [remote.profile] }, remotes: { [] }, nativeID: { "" }, cloudBrowser: { _ in remote.client() })
            let bound = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
            let original = try file("MidWrite-" + mode + ".txt", "source survives equal-byte substituted directory")
            let bytes = try Data(contentsOf: original)
            let client = remote.client()
            let checkpoint: CloudTransferCheckpoints.Checkpoint
            if mode == "replacing-move" {
                try Data("old remote bytes".utf8).write(to: remote.root.appendingPathComponent(original.lastPathComponent))
                let previous = try await client.children(of: nil).first { $0.name == original.lastPathComponent }!
                checkpoint = .replacement(try await PendingCloudReplacement.prepare(original, sourceLocation: original.path,
                    existing: previous, client: client, parent: nil, moveOriginal: original,
                    moveDestination: "Synthetic:/" + original.lastPathComponent, root: roots.replacements))
            } else {
                checkpoint = .upload(try await PendingCloudUpload.prepare(original, source: original.path,
                    client: client, parent: nil, account: client.accountIdentity(),
                    moveOriginal: mode == "move" ? original : nil,
                    moveDestination: mode == "move" ? "Synthetic:/" + original.lastPathComponent : nil, root: roots.uploads))
            }
            let admitted = try await bound.request(checkpoint)
            var swapped = false
            remote.afterUpload = {
                guard !swapped else { return }; swapped = true
                let retained = root.appendingPathComponent("OriginalMidWriteDirectory-" + mode)
                try fm.moveItem(at: remote.root, to: retained)
                // Both paths have the same uploaded bytes and backup names.
                // Only actual parent-directory identity distinguishes them.
                try fm.copyItem(at: retained, to: remote.root)
            }
            let q = try CloudTransferQueue(directory: root.appendingPathComponent("queue-mid-write-" + mode),
                validateBindings: bound.validateBindings, execute: bound.execute)
            let id = try q.enqueue(admitted)
            try await wait { q.snapshot()[0].state == .failed || q.snapshot()[0].state == .completed }
            try check(swapped && q.snapshot()[0].state == .failed && (try q.result(id)) == nil,
                      "Mid-write provider directory swap published a success receipt: " + mode)
            let privateUploads = try fm.contentsOfDirectory(at: remote.root, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(".opencommander-") }
            try check(try Data(contentsOf: original) == bytes && privateUploads.count == 1 && Data(contentsOf: privateUploads[0]) == bytes,
                      "Mid-write directory swap lost source or exact private upload bytes: " + mode)
            try check(!remote.mutations.contains { $0.hasSuffix("->" + original.lastPathComponent) },
                      "Mid-write directory swap published into an unapproved parent: " + mode)
            let changed = try await bound.request(checkpoint)
            try check(changed.remote.map(\.components) == admitted.remote.map(\.components) && changed.remote != admitted.remote,
                      "Mid-write fixture did not isolate an actual directory identity change")
            pass("mid-upload equal-byte directory substitution refuses " + mode + " completion; exact local source preserved and no success receipt")
        }
        do {
            let remote = try Backend(root.appendingPathComponent("LateCancelAuthorityBackend"))
            let factory = CommanderTransferClientFactory(clouds: { [remote.profile] }, remotes: { [] }, nativeID: { "" }, cloudBrowser: { _ in remote.client() })
            let bound = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
            let original = try file("LateCancelAuthority.txt", "verified publication wins late Cancel")
            let job = try await PendingCloudUpload.prepare(original, source: original.path, client: remote.client(), parent: nil,
                account: remote.client().accountIdentity(), root: roots.uploads)
            let admitted = try await bound.request(.upload(job))
            let q = try CloudTransferQueue(directory: root.appendingPathComponent("queue-late-authority-cancel"),
                validateBindings: bound.validateBindings, execute: bound.execute)
            let id = try q.enqueue(admitted)
            var cancelledAtBoundary = false
            remote.afterStorage = {
                if !cancelledAtBoundary && remote.mutations.contains(where: { $0.hasSuffix("->" + job.name) }) {
                    cancelledAtBoundary = true
                    try q.control(id, .cancel)
                }
            }
            try await wait { [.completed, .cancelled, .failed].contains(q.snapshot()[0].state) }
            try check(cancelledAtBoundary && q.snapshot()[0].state == .completed && (try q.result(id)) != nil,
                      "Late Cancel discarded verified publication during authority check")
            try check(try Data(contentsOf: original) == Data(contentsOf: remote.root.appendingPathComponent(job.name)),
                      "Late authority-check Cancel changed verified bytes")
            remote.afterStorage = nil
            try await bound.commitCompleted(q, id: id) { _, _ in }
            pass("Cancel during final directory-authority read retains verified completion receipt, exact bytes and durable History acknowledgment")
        }
        do {
            let client = first.client(), source = try file("New empty Grüße.txt", "")
            let job = try await PendingCloudUpload.prepare(source, source: "Synthetic:/" + source.lastPathComponent,
                client: client, parent: nil, account: client.accountIdentity(), actionKey: "new_file", root: roots.uploads)
            try check(try PendingCloudUpload.pending(root: roots.uploads).contains { $0.id == job.id && $0.actionKey == "new_file" }, "new-file intent lost on reopen")
            let q = try queue("new-file"), id = try q.enqueue(try await adapter.request(.upload(job)))
            try await wait { q.snapshot().first?.state == .completed }
            try check(q.snapshot()[0].progress.total == 0 && q.snapshot()[0].progress.files == 1 && q.snapshot()[0].progress.fileTotal == 1,
                      "Verified empty upload lost known zero bytes/single-file completion")
            let result = try q.result(id)
            guard case .cloud(let record) = result?.operations.first, let undo = record.undo else { throw TestError(text: "new-file completed without verified Undo") }
            try check(record.actionKey == "new_file", "new-file History label became Copy")
            let target = first.root.appendingPathComponent(source.lastPathComponent)
            try check(try Data(contentsOf: target).isEmpty, "new online file not empty")
            let beforeRetry = first.mutations
            _ = try await PendingCloudUpload.resume(job, client: first.client(), root: roots.uploads)
            try check(!beforeRetry.isEmpty && first.mutations == beforeRetry, "verified receipt retry mutated the backend")
            _ = try await PersistentOnlineUndo.undo(undo, client: first.client())
            try check(!fm.fileExists(atPath: target.path), "new online file Undo failed")
            try PendingCloudUpload.finish(job, root: roots.uploads)
            let conflictSource = try file("Existing empty.txt", "")
            try Data().write(to: first.root.appendingPathComponent(conflictSource.lastPathComponent))
            let conflict = try await PendingCloudUpload.prepare(conflictSource, source: "Synthetic:/Existing empty.txt",
                client: client, parent: nil, account: client.accountIdentity(), actionKey: "new_file", root: roots.uploads)
            let mutations = first.mutations
            try await reject({ _ = try await PendingCloudUpload.resume(conflict, client: client, root: roots.uploads) }, "identical pre-existing empty file adopted by New File")
            try check(first.mutations == mutations, "conflicting New File attempted a mutation")
            try check(try Data(contentsOf: first.root.appendingPathComponent(conflict.name)).isEmpty, "conflicting empty file changed")
            try PendingCloudUpload.finish(conflict, root: roots.uploads)
            pass("new-file checkpoint preserves action/empty bytes, verified receipt retry and Undo; identical pre-existing empty file refuses with zero mutations")
        }
        do {
            first.held = true
            let a = try await upload("Prüfung.txt", "first original"), b = try await upload("Second.txt", "second original")
            let ar = try await adapter.request(.upload(a)), br = try await adapter.request(.upload(b))
            try check(ar.intent?.count == 32 && !ar.conflicts(br), "distinct uploads serialized or missing plan digest")
            let q = try queue("parallel"), ai = try q.enqueue(ar), bi = try q.enqueue(br)
            try await wait { first.callbacks.count == 2 }
            try check(q.snapshot().allSatisfy { $0.state == .running }, "two actual Pending uploads not running")
            first.release(); try await wait { q.snapshot().allSatisfy { $0.state == .completed } }
            try check(try Data(contentsOf: first.root.appendingPathComponent(a.name)) == Data("first original".utf8), "upload bytes wrong")
            try check(try Data(contentsOf: first.root.appendingPathComponent(b.name)) == Data("second original".utf8), "second upload bytes wrong")
            try check(try PendingCloudUpload.pending(root: roots.uploads).contains { $0.id == a.id }, "completion removed checkpoint before History")
            var accepted = Set<UUID>(), history = [OperationType]()
            let historyStore = try CommanderHistoryStore(directory: root.appendingPathComponent("durable-history"))
            let commit: (UUID, [OperationType]) throws -> Void = { id, records in
                history = try historyStore.acceptCloud(id: id, operations: records).history
                accepted.insert(id)
            }
            try await adapter.commitCompleted(q, id: ai, history: commit)
            try await adapter.commitCompleted(q, id: ai, history: commit)
            try await adapter.commitCompleted(q, id: bi, history: commit)
            try check(history.count == 2 && accepted.count == 2, "History retry duplicated receipt")
            try check(try !PendingCloudUpload.pending(root: roots.uploads).contains { $0.id == a.id || $0.id == b.id }, "History accepted but checkpoint retained")
            guard case .cloud(let record) = history[0], let undo = record.undo else { throw TestError(text: "missing upload Undo") }
            _ = try await PersistentOnlineUndo.undo(undo, client: first.client())
            try check(!fm.fileExists(atPath: first.root.appendingPathComponent(a.name).path), "queued upload Undo failed")
            pass("two real Pending upload state machines overlap, verify exact bytes, retain journals until deduplicated History acceptance and Undo")
        }
        do {
            let job = try await upload("Earlier failure.txt", "verified retry")
            let request = try await adapter.request(.upload(job))
            var q: CloudTransferQueue? = try queue("earlier-failure")
            let failure = HistoryFailure(CloudConnection.failure("cloud_timeout"))
            first.afterList = {
                first.afterList = nil
                throw CloudConnection.failure("cloud_timeout")
            }
            let id = try q!.enqueue(request)
            try await wait { q!.snapshot()[0].state == .failed }
            try check(q!.snapshot()[0].failure == failure, "failure was not recorded")
            q = nil
            q = try queue("earlier-failure")
            first.held = true; first.heldOperation = "upload"
            try q!.resume(id)
            try await wait { !first.callbacks.isEmpty }
            try check(q!.snapshot()[0].state == .running && q!.snapshot()[0].failure == nil &&
                      q!.snapshot()[0].previousFailure == failure, "retry discarded or misclassified previous failure")
            first.release()
            try await wait { q!.snapshot()[0].state == .completed }
            let directory = root.appendingPathComponent("history-earlier-failure")
            do {
                let store = try CommanderHistoryStore(directory: directory)
                try await adapter.commitCompleted(q!, id: id) { id, operations in
                    _ = try store.acceptCloud(id: id, operations: operations)
                }
            }
            let saved = try CommanderHistoryStore(directory: directory).snapshot()
            guard saved.history.count == 1, case .cloud(var record) = saved.history[0],
                  let undo = record.undo else { throw TestError(text: "retried upload History lost completion") }
            try check(record.failure == nil && record.earlierTransferFailure?.failure == failure,
                      "reopened History lost prior failure or treated it as current")
            _ = try await PersistentOnlineUndo.undo(undo, client: first.client())
            record.markUndoCompleted()
            try check(record.earlierTransferFailure?.failure == failure && record.failure == nil,
                      "Undo erased the previous transfer failure")
            pass("retry keeps the latest earlier cloud failure in the active card and durable successful History, including Undo")
        }
        do {
            first.held = true; first.heldOperation = "rename"
            let job = try await upload("Pause.txt", "pause original"), request = try await adapter.request(.upload(job))
            let q = try queue("pause"), id = try q.enqueue(request)
            try await wait { first.callbacks.count == 1 }; try q.control(id, .pause)
            try await wait { q.snapshot()[0].state == .paused }
            try check(try PendingCloudUpload.pending(root: roots.uploads).contains { $0.id == job.id }, "pause lost staged journal")
            first.held = false
            try q.resume(id); try await wait { q.snapshot()[0].state == .completed }
            try check(first.mutations.filter { $0.hasPrefix("rename:") && $0.hasSuffix("->Pause.txt") }.count == 1, "resume blindly replayed acknowledged backend publication")
            try await adapter.commitCompleted(q, id: id) { _, _ in }
            pass("pause after actual final-name publication keeps checkpoint; retry reconciles content without duplicate publication or inferred destructive Undo")
        }
        do {
            let payload = "confirmed private upload"
            let bytes = Int64(payload.utf8.count)
            let job = try await upload("VerificationProgress.txt", payload)
            let request = try await adapter.request(.upload(job))
            try check(try adapter.recoverProgress(request) == nil, "an unacknowledged upload received a progress floor")
            let queueRoot = root.appendingPathComponent("queue-flat-verify-progress")
            var freshProgress: [CloudTransferQueue.Progress] = []
            var q: CloudTransferQueue? = try .init(directory: queueRoot, recoverProgress: adapter.recoverProgress,
                validateBindings: adapter.validateBindings, execute: { request, report in
                    try await adapter.execute(request) { update in freshProgress.append(update); report(update) }
                })
            first.held = true; first.heldOperation = "download"
            let id = try q!.enqueue(request)
            try await wait { !first.callbacks.isEmpty }
            try check(freshProgress.contains { $0.phase == .verifying } &&
                      !freshProgress.contains { $0.phase == .reading }, "fresh upload readback appeared as a download")
            try q!.control(id, .pause)
            try await wait { q!.snapshot()[0].state == .paused }
            first.held = false
            let expected = CloudTransferQueue.Progress(phase: .verifying, bytes: bytes, total: bytes, files: 0, fileTotal: 1)
            try check(try adapter.recoverProgress(request) == expected, "cold hint did not recover the private verification state")
            q = nil
            var observed: [CloudTransferQueue.Progress] = []
            q = try .init(directory: queueRoot, recoverProgress: adapter.recoverProgress,
                validateBindings: adapter.validateBindings, execute: { request, report in
                    try await adapter.execute(request) { update in observed.append(update); report(update) }
                })
            let uploadsBefore = first.mutations.filter { $0.hasPrefix("upload:") }.count
            try q!.resume(id)
            try await wait { [.completed, .failed].contains(q!.snapshot()[0].state) }
            try check(q!.snapshot()[0].state == .completed && q!.snapshot()[0].id == id &&
                      observed.count >= 2 && observed.first == expected &&
                      observed.allSatisfy { $0.phase == .verifying && $0.bytes == bytes && $0.total == bytes } &&
                      observed.last?.files == 1 && first.mutations.filter { $0.hasPrefix("upload:") }.count == uploadsBefore,
                      "retry reset confirmed upload progress, replayed upload, or failed verified completion")
            try await adapter.commitCompleted(q!, id: id) { _, _ in }
            pass("acknowledged flat upload keeps verification progress through cold queue reopen and provider reads")
        }
        do {
            let job = try await upload("HistoryFailure.txt", "retain original"), request = try await adapter.request(.upload(job))
            let q = try queue("history-failure"), id = try q.enqueue(request)
            try await wait { q.snapshot()[0].state == .completed }
            try await reject({ try await adapter.commitCompleted(q, id: id) { _, _ in throw POSIXError(.ENOSPC) } }, "failed History accepted")
            try check(try PendingCloudUpload.pending(root: roots.uploads).contains { $0.id == job.id }, "History failure deleted recovery journal")
            try await adapter.commitCompleted(q, id: id) { _, _ in }
            pass("failed History persistence preserves provider journal and verified queue receipt until successful retry")
        }
        do {
            let job = try await upload("CleanupFailure.txt", "retain receipt ownership"), request = try await adapter.request(.upload(job))
            let q = try queue("cleanup-failure"), id = try q.enqueue(request)
            try await wait { q.snapshot()[0].state == .completed }
            let manifest = PendingCloudUpload.folder(job, root: roots.uploads).appendingPathComponent("job.json")
            let saved = try Data(contentsOf: manifest), mutations = first.mutations.count
            let history = try CommanderHistoryStore(directory: root.appendingPathComponent("cleanup-history"))
            let commit: (UUID, [OperationType]) throws -> Void = { key, records in _ = try history.acceptCloud(id: key, operations: records) }
            try Data("malformed owned fixture".utf8).write(to: manifest)
            try await reject({ try await adapter.commitCompleted(q, id: id, history: commit) }, "Malformed cleanup journal accepted")
            try check(q.snapshot()[0].historyCommitted != true && !q.snapshot()[0].canForget, "Cleanup failure released card ownership")
            try q.forgetCompleted()
            try check(q.snapshot().count == 1 && fm.fileExists(atPath: manifest.path), "Remove completed orphaned recovery journal")
            try check(try history.snapshot().history.count == 1, "History was not durable before cleanup")
            try saved.write(to: manifest)
            try await adapter.commitCompleted(q, id: id, history: commit)
            try check(q.snapshot()[0].canForget && !fm.fileExists(atPath: manifest.path), "Successful cleanup did not release card")
            try check(try history.snapshot().history.count == 1 && first.mutations.count == mutations, "Cleanup retry duplicated History or provider mutation")
            pass("journal cleanup failure retains completed-card ownership despite durable History; remove-completed cannot orphan recovery; retry deduplicates without provider replay")
        }
        do {
            let job = try await upload("OfflineCompletion.txt", "already verified remote bytes")
            let q = try queue("offline-completion"), id = try q.enqueue(await adapter.request(.upload(job)))
            try await wait { q.snapshot()[0].state == .completed }
            let folder = PendingCloudUpload.folder(job, root: roots.uploads), manifest = folder.appendingPathComponent("job.json")
            let saved = try Data(contentsOf: manifest), account = first.account, mutations = first.mutations.count
            defer { first.account = account }
            first.account = "different-account-after-verified-completion"
            var clientCalls = 0, resolverCalls = 0
            let offline = CloudTransferCheckpoints(roots: roots, client: { _ in
                clientCalls += 1; throw CloudConnection.failure("cloud_auth_required")
            }, reservation: { _, _, _ in
                resolverCalls += 1; throw POSIXError(.ENETDOWN)
            })
            let history = try CommanderHistoryStore(directory: root.appendingPathComponent("offline-completion-history"))
            let commit: (UUID, [OperationType]) throws -> Void = { key, records in _ = try history.acceptCloud(id: key, operations: records) }
            var altered = try JSONSerialization.jsonObject(with: saved) as! [String: Any]
            altered["source"] = "Synthetic:/changed immutable source"
            try CommanderPrivateStore(folder).write(try JSONSerialization.data(withJSONObject: altered), name: "job.json", maximum: 32 * 1024 * 1024)
            try await reject({ try await offline.commitCompleted(q, id: id, history: commit) }, "Changed valid journal accepted by offline cleanup")
            try check(!q.snapshot()[0].canForget && fm.fileExists(atPath: manifest.path), "Changed journal lost completion ownership")
            try CommanderPrivateStore(folder).write(saved, name: "job.json", maximum: 32 * 1024 * 1024)
            try await offline.commitCompleted(q, id: id, history: commit)
            try check(q.snapshot()[0].canForget && !fm.fileExists(atPath: manifest.path), "Verified offline cleanup did not finish")
            try check(clientCalls == 0 && resolverCalls == 0 && first.mutations.count == mutations, "Completion cleanup contacted or modified a provider")
            try check(try history.snapshot().history.count == 1 && Data(contentsOf: first.root.appendingPathComponent(job.name)) == Data("already verified remote bytes".utf8), "Offline completion lost old-account History or remote bytes")
            pass("verified completion finalizes offline/after account change with zero client/resolver calls; valid changed intent refuses, restoring original permits one History row and private cleanup")
        }
        do {
            let job = try await upload("Binding.txt", "old account original"), request = try await adapter.request(.upload(job))
            let previous = first.mutations.count; first.account = "changed-account"
            let q = try queue("binding"), id = try q.enqueue(request)
            try await wait { q.snapshot()[0].state == .failed }
            try check(first.mutations.count == previous && !fm.fileExists(atPath: first.root.appendingPathComponent(job.name).path), "old job wrote different account")
            first.account = "synthetic-account"; try q.resume(id)
            try await wait { q.snapshot()[0].state == .completed }
            try await adapter.commitCompleted(q, id: id) { _, _ in }
            pass("real checkpoint account change blocks before mutations; same-job retry requires original account")
        }
        do {
            let job = try await upload("Tampered.txt", "trusted original"), request = try await adapter.request(.upload(job))
            let manifest = PendingCloudUpload.folder(job, root: roots.uploads).appendingPathComponent("job.json")
            let original = try Data(contentsOf: manifest)
            var json = try JSONSerialization.jsonObject(with: original) as! [String: Any]
            var content = json["content"] as! [String: String]
            content[""] = "sha256:" + String(repeating: "B", count: 44)
            json["content"] = content
            try JSONSerialization.data(withJSONObject: json).write(to: manifest, options: .atomic)
            let reread = try PendingCloudUpload.pending(root: roots.uploads).first { $0.id == job.id }!
            let changed = try await adapter.request(.upload(reread))
            try check(changed.source == request.source && changed.destination == request.destination && changed.bindings == request.bindings && changed.intent != request.intent,
                      "full content plan digest did not distinguish same source/destination/account")
            let before = first.mutations.count, q = try queue("tamper"), id = try q.enqueue(request)
            try await wait { q.snapshot()[0].state == .failed }
            try check(first.mutations.count == before, "changed immutable journal executed")
            try original.write(to: manifest, options: .atomic); try q.resume(id)
            try await wait { q.snapshot()[0].state == .completed }; try await adapter.commitCompleted(q, id: id) { _, _ in }
            pass("changed journal plan with same UUID/account is refused before execution by full intent digest")
        }
        do {
            let job = try await upload("SourceMove.txt", "local original retained", move: true)
            let manifest = PendingCloudUpload.folder(job, root: roots.uploads).appendingPathComponent("job.json")
            try check((try fm.attributesOfItem(atPath: manifest.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600, "Move capability journal not private")
            let q = try queue("local-upload-move"), id = try q.enqueue(await adapter.request(.upload(job)))
            try await wait { q.snapshot()[0].state == .completed }
            guard case .cloud(let record) = try q.result(id)!.operations[0], let undo = record.undo else { throw TestError(text: "local move Undo absent") }
            try check(!fm.fileExists(atPath: local.appendingPathComponent(job.name).path) && undo.localSourceRestore != nil, "local source not safely retained")
            try check(q.snapshot()[0].progress.total == Int64(Data("local original retained".utf8).count) &&
                q.snapshot()[0].progress.bytes == q.snapshot()[0].progress.total && q.snapshot()[0].progress.files == 1,
                "Verified source move did not retain known byte/file totals")
            try check(undo.localSourceRestore?.access == job.moveIntent?.access && undo.localSourceRestore?.access != nil, "Source access not retained by durable Undo")
            try await adapter.commitCompleted(q, id: id) { _, _ in }
            if let cap = undo.localSourceRestore?.access {
                var corrupt = undo
                corrupt.localSourceRestore?.access = .init(parent: cap.parent, physical: cap.physical, device: cap.device, inode: cap.inode, token: .init(bookmark: Data([0]), scoped: true))
                let mutations = first.mutations.count
                try await reject({ _ = try await PersistentOnlineUndo.undo(corrupt, client: first.client()) }, "Invalid source grant permitted destructive Undo")
                try check(first.mutations.count == mutations && !fm.fileExists(atPath: local.appendingPathComponent(job.name).path), "Denied Undo changed local/cloud source")
            }
            _ = try await PersistentOnlineUndo.undo(undo, client: first.client())
            try check(try Data(contentsOf: local.appendingPathComponent(job.name)) == Data("local original retained".utf8), "local upload move Undo failed")
            pass("queued local-to-cloud move retains source with verified Undo and original bytes")
        }
        for replacing in [false, true] {
            let name = replacing ? "StaleReplaceSource.txt" : "StaleUploadSource.txt"
            let original = try file(name, "same bytes, different selected object")
            let access = try CommanderLocalMoveAccess.capture(original)
            let selectedFingerprint = try await CommanderLocalMoveAccess.fingerprint(original)
            let oldSource = local.appendingPathComponent("retained-" + name)
            try fm.moveItem(at: original, to: oldSource)
            try Data(contentsOf: oldSource).write(to: original)
            let staging = root.appendingPathComponent("stale-stage-" + UUID().uuidString)
            try fm.createDirectory(at: staging, withIntermediateDirectories: false)
            let staged = staging.appendingPathComponent(name)
            try Data(contentsOf: original).write(to: staged)
            let client = first.client(), mutations = first.mutations.count
            if replacing {
                let previous = Data("existing remote original".utf8)
                try previous.write(to: first.root.appendingPathComponent(name))
                let existing = try await client.children(of: nil).first { $0.name == name }!
                try await reject({ _ = try await PendingCloudReplacement.prepare(staged, sourceLocation: original.path, existing: existing, client: client, parent: nil, moveOriginal: original, moveDestination: "Synthetic:/" + name, moveAccess: access, moveFingerprint: selectedFingerprint, root: roots.replacements) }, "Replacement adopted a changed selected source")
                try check(try Data(contentsOf: first.root.appendingPathComponent(name)) == previous, "Stale selected source changed existing remote")
            } else {
                try await reject({ _ = try await PendingCloudUpload.prepare(staged, source: original.path, client: client, parent: nil, account: first.account, moveOriginal: original, moveDestination: "Synthetic:/" + name, moveAccess: access, moveFingerprint: selectedFingerprint, root: roots.uploads) }, "Upload adopted a changed selected source")
                try check(!fm.fileExists(atPath: first.root.appendingPathComponent(name).path), "Stale selected source uploaded")
            }
            try check(first.mutations.count == mutations && Data(contentsOf: original) == Data(contentsOf: oldSource), "Stale selection changed provider or either source")
            pass(replacing ? "replacing move refuses changed selected source inode despite equal bytes before provider writes; existing remote and both sources preserved" : "new cloud move refuses changed selected source inode despite equal bytes before provider writes; both sources preserved")
        }
        for legacy in [false, true] {
            var job = try await upload(legacy ? "LegacySourceContext.txt" : "InvalidSourceGrant.txt", "unmodified source", move: true)
            guard let cap = job.moveIntent?.access else { throw TestError(text: "Missing new move access") }
            if legacy { job.moveIntent?.access = nil }
            else { job.moveIntent?.access = .init(parent: cap.parent, physical: cap.physical, device: cap.device, inode: cap.inode, token: .init(bookmark: Data([0]), scoped: true)) }
            try CommanderPrivateStore(PendingCloudUpload.folder(job, root: roots.uploads)).write(try JSONEncoder().encode(job), name: "job.json", maximum: 32 * 1024 * 1024)
            let area = root.appendingPathComponent(legacy ? "legacy-access-queue" : "invalid-access-queue")
            var q: CloudTransferQueue? = try .init(directory: area, validateBindings: adapter.validateBindings, execute: adapter.execute)
            let mutations = first.mutations.count, request = try await adapter.request(.upload(job))
            let id = try q!.enqueue(request)
            try await wait { q!.snapshot()[0].state == .failed }
            try check(first.mutations.count == mutations && Data(contentsOf: local.appendingPathComponent(job.name)) == Data("unmodified source".utf8), "Unverified source grant allowed upload/retention mutation")
            try check(try q!.result(id) == nil, "Failed source grant invented completion")
            if legacy {
                q = nil; await Task.yield()
                q = try .init(directory: area, validateBindings: adapter.validateBindings, execute: adapter.execute)
                let language = L10n.currentLanguage; L10n.currentLanguage = "de"; defer { L10n.currentLanguage = language }
                try check(q!.snapshot()[0].failure?.message == L10n.get("cloud_move_source_reselect") && q!.snapshot()[0].failure?.message.contains("Quellordner") == true, "Source-reselection failure lost localization across queue reopen")
            }
            pass(legacy ? "legacy move without initial parent authority refuses before provider writes; exact source remains and localized replanning reason survives reopen" : "malformed persisted source grant refuses before provider upload or local retention; no receipt or success invented")
        }
        do {
            let source = try file("Replacement.txt", "replacement current"), old = Data("replacement old".utf8)
            try old.write(to: first.root.appendingPathComponent(source.lastPathComponent))
            let client = first.client(), existing = try await client.children(of: nil).first { $0.name == source.lastPathComponent }!
            let job = try await PendingCloudReplacement.prepare(source, sourceLocation: source.path, existing: existing, client: client, parent: nil, root: roots.replacements)
            try check(CloudTransferCheckpoints.queueRecoveryEligible(.replacement(job), roots: roots, client: factory), "Flat replacement recovery bypassed durable admission")
            let request = try await adapter.request(.replacement(job))
            try check(request.remote.contains { $0.components.last == source.lastPathComponent }, "Replacement validated parent but omitted exact target leaf authority")
            let refusingLeaf = CloudTransferCheckpoints(roots: roots, client: factory, reservation: { binding, path, writing in
                if path?.hasSuffix(source.lastPathComponent) == true { throw CloudConnection.failure("cloud_invalid") }
                return [.init(namespace: binding.endpoint + ":" + binding.account, components: [], writing: writing)]
            })
            let beforeAdmission = first.mutations.count
            try await reject({ _ = try await refusingLeaf.request(.replacement(job)) }, "Parent-only authority admitted unverified replacement leaf")
            try check(first.mutations.count == beforeAdmission, "Refused replacement admission mutated provider")
            let q = try queue("replacement"), id = try q.enqueue(request)
            try await wait { q.snapshot()[0].state == .completed }
            guard case .cloud(let record) = try q.result(id)!.operations[0], let undo = record.undo else { throw TestError(text: "replacement Undo absent") }
            try await adapter.commitCompleted(q, id: id) { _, _ in }
            try check(try Data(contentsOf: first.root.appendingPathComponent(source.lastPathComponent)) == Data("replacement current".utf8), "replacement publication wrong")
            _ = try await PersistentOnlineUndo.undo(undo, client: first.client())
            try check(try Data(contentsOf: first.root.appendingPathComponent(source.lastPathComponent)) == old, "replacement Undo lost old content")
            pass("queued confirmed replacement preserves verified previous version and restores it through Undo")
        }
        do {
            let bytes = Data("cross original".utf8); try bytes.write(to: first.root.appendingPathComponent("Cross.txt"))
            let source = first.client(), target = second.client(), item = try await source.children(of: nil).first { $0.name == "Cross.txt" }!
            let job = try await PendingCrossCloudMove.prepare(item, source: source, target: target, parent: nil, name: item.name,
                sourceLocation: "Synthetic-first:/Cross.txt", destinationLocation: "Synthetic-second:/Cross.txt", root: roots.crossMoves)
            let request = try await adapter.request(.crossMove(job))
            try check(request.bindings.count == 2 && request.remote.allSatisfy(\.writing), "cross-move source/target account reservations missing")
            let q = try queue("cross"), id = try q.enqueue(request)
            try await wait { q.snapshot()[0].state == .completed }
            guard case .cloud(let record) = try q.result(id)!.operations[0], let undo = record.undo else { throw TestError(text: "cross Undo absent") }
            try check(try Data(contentsOf: second.root.appendingPathComponent("Cross.txt")) == bytes, "cross target not verified")
            try check(!fm.fileExists(atPath: first.root.appendingPathComponent("Cross.txt").path), "cross source not retained")
            try await adapter.commitCompleted(q, id: id) { _, _ in }
            _ = try await PersistentOnlineUndo.undo(undo, client: second.client(), sourceClient: first.client())
            try check(try Data(contentsOf: first.root.appendingPathComponent("Cross.txt")) == bytes, "cross Undo original bytes wrong")
            pass("queued cross-cloud move uses both original account bindings, verifies destination, retains source and supports Undo")
        }
        for mode in ["restart", "replace-restart", "target-swap", "post-retention-target-swap", "replacement-retirement-timeout"] {
            let retirementTimeout = mode == "replacement-retirement-timeout"
            let source = try Backend(root.appendingPathComponent("BoundCrossSource-" + mode), kind: retirementTimeout ? "dropbox" : "drive")
            let target = try Backend(root.appendingPathComponent("BoundCrossTarget-" + mode))
            source.storageNamespaceSeed = "owned-source-" + mode; target.storageNamespaceSeed = "owned-target-" + mode
            let factory = CommanderTransferClientFactory(clouds: { [source.profile, target.profile] }, remotes: { [] }, nativeID: { "" },
                cloudBrowser: { profile in profile.id == source.profile.id ? source.client() : target.client() })
            let bound = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
            let bytes = Data(("cross queued authority " + mode).utf8), name = "BoundCross-" + mode + ".txt"
            try bytes.write(to: source.root.appendingPathComponent(name))
            let sourceClient = source.client(), targetClient = target.client()
            let item = try await sourceClient.children(of: nil).first { $0.name == name }!
            var replacing: OneDriveItem?
            let old = Data("previous exact target bytes".utf8)
            if mode == "replace-restart" || retirementTimeout {
                try old.write(to: target.root.appendingPathComponent(name))
                replacing = try await targetClient.children(of: nil).first { $0.name == name }
            }
            let job = try await PendingCrossCloudMove.prepare(item, source: sourceClient, target: targetClient,
                parent: nil, name: name, sourceLocation: "OwnedSource:/" + name, destinationLocation: "OwnedTarget:/" + name,
                replacing: replacing, root: roots.crossMoves)
            let request = try await bound.request(.crossMove(job))
            try check(request.bindings.count == 2 && request.remote.count == 4 && request.remote.allSatisfy(\.writing) &&
                request.remote.filter { !$0.components.isEmpty }.allSatisfy { $0.parentProviderID != nil },
                "Cross move omitted actual source/target leaf or directory authority")
            var swapped = false
            if mode == "target-swap" {
                target.afterUpload = {
                    guard !swapped else { return }; swapped = true
                    let retained = root.appendingPathComponent("OriginalBoundCrossTarget")
                    try fm.moveItem(at: target.root, to: retained);try fm.copyItem(at: retained, to: target.root)
                }
            } else if mode == "post-retention-target-swap" {
                source.afterRename = {
                    guard !swapped else { return }; swapped = true
                    let retained = root.appendingPathComponent("OriginalPostRetentionTarget")
                    try fm.moveItem(at: target.root, to: retained);try fm.copyItem(at: retained, to: target.root)
                }
            } else if retirementTimeout {
                source.afterRename = { throw CloudProviderErrors.temporary("cloud_timeout") }
            } else { target.held = true }
            let area = root.appendingPathComponent("queue-bound-cross-" + mode)
            var q: CloudTransferQueue? = try .init(directory: area, validateBindings: bound.validateBindings, execute: bound.execute)
            let id = try q!.enqueue(request)
            if mode == "restart" || mode == "replace-restart" {
                try await wait { !target.callbacks.isEmpty }
                try q!.control(id, .pause)
                try await wait { q!.snapshot()[0].state == .paused }
                try check(try Data(contentsOf: source.root.appendingPathComponent(name)) == bytes, "Paused cross move retained source before publication")
                q = nil; target.held = false
                q = try .init(directory: area, validateBindings: bound.validateBindings, execute: bound.execute)
                try check(q!.snapshot()[0].id == id && q!.snapshot()[0].state == .paused, "Cross queue reopen lost paused stable job")
                try q!.resume(id)
            }
            try await wait { [.completed, .failed].contains(q!.snapshot()[0].state) }
            if retirementTimeout {
                let job = q!.snapshot()[0]
                let retained = try fm.contentsOfDirectory(at: source.root, includingPropertiesForKeys: nil)
                    .filter { $0.lastPathComponent.hasPrefix(".OpenCommander-Moved-") }
                try check(job.state == .failed && job.failure?.providerKey == "cloud_timeout" && (try q!.result(id)) == nil &&
                    retained.count == 1 && !fm.fileExists(atPath: source.root.appendingPathComponent(name).path) &&
                    Data(contentsOf: retained[0]) == bytes && Data(contentsOf: target.root.appendingPathComponent(name)) == bytes,
                    "A lost retirement reply should preserve both recovery state and the existing publication")
                let sourceMutations = source.mutations, targetMutations = target.mutations
                let targetDownloads = target.downloadRequests
                source.afterRename = nil
                q = nil
                q = try .init(directory: area, validateBindings: bound.validateBindings, execute: bound.execute)
                try q!.resume(id)
                try await wait { [.completed, .failed].contains(q!.snapshot()[0].state) }
                try check(q!.snapshot()[0].state == .completed && source.mutations == sourceMutations && target.mutations == targetMutations &&
                    target.downloadRequests - targetDownloads == 2, "Resuming an already-retained source should verify both destination objects once without replaying a write")
                guard case .cloud(let record) = try q!.result(id)!.operations[0], let undo = record.undo else {
                    throw TestError(text: "Retained replacement retry Undo absent")
                }
                try await bound.commitCompleted(q!, id: id) { _, _ in }
                _ = try await PersistentOnlineUndo.undo(undo, client: target.client(), sourceClient: source.client())
                try check(try Data(contentsOf: source.root.appendingPathComponent(name)) == bytes &&
                    Data(contentsOf: target.root.appendingPathComponent(name)) == old, "Retried replacement Undo did not restore both original files")
                pass("replacing Dropbox-to-Drive move resumes a lost retirement reply without repeating destination reads or writes and restores both originals through Undo")
            } else if mode == "post-retention-target-swap" {
                let sourceRetained = try fm.contentsOfDirectory(at: source.root, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix(".OpenCommander-Moved-") }
                try check(swapped && q!.snapshot()[0].state == .failed && (try q!.result(id)) == nil && sourceRetained.count == 1 &&
                    !fm.fileExists(atPath: source.root.appendingPathComponent(name).path) && Data(contentsOf: sourceRetained[0]) == bytes,
                    "Post-retention target swap lost recovery bytes or published success")
                let substitute = root.appendingPathComponent("SubstitutedPostRetentionTarget")
                try fm.moveItem(at: target.root, to: substitute)
                try fm.moveItem(at: root.appendingPathComponent("OriginalPostRetentionTarget"), to: target.root)
                source.afterRename = nil
                try q!.resume(id)
                try await wait { [.completed, .failed].contains(q!.snapshot()[0].state) }
                try check(q!.snapshot()[0].state == .completed, "Exact directory restoration could not reconcile retained source")
                guard case .cloud(let record) = try q!.result(id)!.operations[0], let undo = record.undo else { throw TestError(text: "Retained retry Undo absent") }
                try await bound.commitCompleted(q!, id: id) { _, _ in }
                _ = try await PersistentOnlineUndo.undo(undo, client: target.client(), sourceClient: source.client())
                try check(try Data(contentsOf: source.root.appendingPathComponent(name)) == bytes && !fm.fileExists(atPath: target.root.appendingPathComponent(name).path),
                    "Retained retry Undo lost original source")
                pass("final queue authority rejects target swap after source retention, preserves exact recovery; restoring actual directory resumes same job and two-sided Undo")
            } else if mode == "target-swap" {
                try check(swapped && q!.snapshot()[0].state == .failed && (try q!.result(id)) == nil &&
                    Data(contentsOf: source.root.appendingPathComponent(name)) == bytes,
                    "Substituted cross target allowed source retention/success")
                pass("actual factory cross move detects equal-byte target-directory swap before source retention; source exact, no success receipt")
            } else {
                try check(q!.snapshot()[0].state == .completed && Data(contentsOf: target.root.appendingPathComponent(name)) == bytes &&
                    !fm.fileExists(atPath: source.root.appendingPathComponent(name).path), "Reopened bound cross move did not complete verified publication/retention")
                guard case .cloud(let record) = try q!.result(id)!.operations[0], let undo = record.undo else { throw TestError(text: "Bound cross Undo missing") }
                try await bound.commitCompleted(q!, id: id) { _, _ in }
                _ = try await PersistentOnlineUndo.undo(undo, client: target.client(), sourceClient: source.client())
                try check(try Data(contentsOf: source.root.appendingPathComponent(name)) == bytes, "Bound cross Undo lost source bytes")
                if replacing != nil { try check(try Data(contentsOf: target.root.appendingPathComponent(name)) == old, "Bound cross replacement Undo lost previous target") }
                else { try check(!fm.fileExists(atPath: target.root.appendingPathComponent(name).path), "Bound cross Undo left target") }
                pass("actual factory cross " + mode + " after committed upload/Pause/reopen resumes same job, verifies bytes and preserves two-sided Undo")
            }
        }
        do {
            let source = try file("ReplacementMove.txt", "replacement move new"), old = Data("replacement move old".utf8)
            try old.write(to: first.root.appendingPathComponent(source.lastPathComponent))
            let client = first.client(), existing = try await client.children(of: nil).first { $0.name == source.lastPathComponent }!
            let job = try await PendingCloudReplacement.prepare(source, sourceLocation: source.path, existing: existing, client: client, parent: nil,
                moveOriginal: source, moveDestination: "Synthetic:/ReplacementMove.txt", root: roots.replacements)
            let q = try queue("replacement-move"), id = try q.enqueue(await adapter.request(.replacement(job)))
            try await wait { q.snapshot()[0].state == .completed }
            guard case .cloud(let record) = try q.result(id)!.operations[0], let undo = record.undo else { throw TestError(text: "replacement move Undo absent") }
            try check(!fm.fileExists(atPath: source.path) && undo.localSourceRestore != nil && undo.previous != nil, "replacement move recovery missing")
            try await adapter.commitCompleted(q, id: id) { _, _ in }
            _ = try await PersistentOnlineUndo.undo(undo, client: first.client())
            try check(try Data(contentsOf: source) == Data("replacement move new".utf8), "replacement move local original lost")
            try check(try Data(contentsOf: first.root.appendingPathComponent(source.lastPathComponent)) == old, "replacement move cloud old version lost")
            pass("queued replacing local move restores both local source and previous cloud version through Undo")
        }
        do {
            let source = try file("StandaloneLocalMove.txt", "standalone source"), client = first.client()
            try await client.uploadTree(source, parent: nil)
            let uploaded = try await PersistentOnlineUndo.uploaded(client, parent: nil, name: source.lastPathComponent,
                content: RemoteContent.snapshotAsync(source), account: client.accountIdentity())
            let job = try await PendingLocalCloudMove.prepare(source, uploaded: uploaded, destinationLocation: "Synthetic:/StandaloneLocalMove.txt", root: roots.localMoves)
            let q = try queue("standalone-local"), id = try q.enqueue(await adapter.request(.localMove(job)))
            try await wait { q.snapshot()[0].state == .completed }
            guard case .cloud(let record) = try q.result(id)!.operations[0], let undo = record.undo else { throw TestError(text: "standalone local Undo absent") }
            try await adapter.commitCompleted(q, id: id) { _, _ in }
            _ = try await PersistentOnlineUndo.undo(undo, client: first.client())
            try check(try Data(contentsOf: source) == Data("standalone source".utf8), "standalone retained local source not restored")
            pass("standalone local-retention checkpoint executes, acknowledges and restores exact original")
        }
        do {
            let bytes = Data("standalone online source".utf8), name = "StandaloneOnlineMove.txt"
            try bytes.write(to: first.root.appendingPathComponent(name)); try bytes.write(to: second.root.appendingPathComponent(name))
            let source = first.client(), target = second.client(), item = try await source.children(of: nil).first { $0.name == name }!
            let content = try await CommanderOnlineTools.contentSnapshot(source, item: item)
            let uploaded = try await PersistentOnlineUndo.uploaded(target, parent: nil, name: name, content: content, account: target.accountIdentity())
            let job = try await PendingOnlineMove.prepare(source, item: item, content: content, uploaded: uploaded,
                sourceLocation: "Synthetic-first:/" + name, destinationLocation: "Synthetic-second:/" + name, root: roots.onlineMoves)
            let q = try queue("standalone-online"), id = try q.enqueue(await adapter.request(.onlineMove(job)))
            try await wait { q.snapshot()[0].state == .completed }
            guard case .cloud(let record) = try q.result(id)!.operations[0], let undo = record.undo else { throw TestError(text: "standalone online Undo absent") }
            try await adapter.commitCompleted(q, id: id) { _, _ in }
            _ = try await PersistentOnlineUndo.undo(undo, client: second.client(), sourceClient: first.client())
            try check(try Data(contentsOf: first.root.appendingPathComponent(name)) == bytes, "standalone online source not restored")
            pass("standalone online-retention checkpoint rechecks both bindings, commits and restores source through Undo")
        }
        do {
            let name = "ProviderReceiptReadback.txt"
            let input = try file(name, "persisted provider receipt")
            let area = root.appendingPathComponent("provider-receipt-readback")
            let client = first.client()
            let job = try await PendingCloudUpload.prepare(input, source: input.path, client: client, parent: nil,
                                                            account: client.accountIdentity(), root: area)
            let original = try await PendingCloudUpload.resume(job, client: client, root: area)
            try check(original != nil && job.providerFlatPublication == 1, "Provider readback receipt missing")
            let reads = first.downloadRequests
            let reopened = try await PendingCloudUpload.resume(job, client: first.client(), root: area)
            try check(reopened == original && first.downloadRequests == reads + 1,
                      "Reopening a regular provider receipt did not perform exactly one verified download")
            let published = first.root.appendingPathComponent(name)
            let retained = first.root.appendingPathComponent("ProviderReceiptReadback-retained.txt")
            try fm.moveItem(at: published, to: retained)
            try fm.copyItem(at: retained, to: published)
            let beforeAttempt = first.downloadRequests
            try await reject({
                _ = try await PendingCloudUpload.resume(job, client: first.client(), root: area)
            }, "Provider receipt adopted a same-byte object with a different identity")
            try check(first.downloadRequests == beforeAttempt && (try Data(contentsOf: published)) == Data(contentsOf: retained),
                      "Provider receipt downloaded or modified a foreign same-byte object")
            pass("recovered regular provider receipt performs one verified read and refuses a same-byte object identity swap")
        }
        for moving in [true, false] {
            let name = "CrossReplacement.txt", bytes = Data("cross replacement source".utf8), previous = Data("cross replacement previous".utf8)
            try bytes.write(to: first.root.appendingPathComponent(name)); try previous.write(to: second.root.appendingPathComponent(name))
            let source = first.client(), target = second.client()
            let item = try await source.children(of: nil).first { $0.name == name }!, replacing = try await target.children(of: nil).first { $0.name == name }!
            let job = try await PendingCrossCloudMove.prepare(item, source: source, target: target, parent: nil, name: name,
                sourceLocation: "Synthetic-first:/" + name, destinationLocation: "Synthetic-second:/" + name, replacing: replacing, move: moving, root: roots.crossMoves)
            try check(CloudTransferCheckpoints.queueRecoveryEligible(.crossMove(job), roots: roots, client: factory), "Replacing flat cross move recovery bypassed durable admission")
            let q = try queue(moving ? "cross-replace" : "cross-copy-replace"), id = try q.enqueue(await adapter.request(.crossMove(job)))
            try await wait { q.snapshot()[0].state == .completed }
            guard case .cloud(let record) = try q.result(id)!.operations[0], let undo = record.undo else { throw TestError(text: "cross replacement Undo absent") }
            try check(undo.previous != nil && (moving ? undo.sourceRestore != nil : undo.sourceRestore == nil), "cross replacing move lost previous/source recovery")
            try await adapter.commitCompleted(q, id: id) { _, _ in }
            if moving {
                guard let retained = undo.sourceRestore?.recovery, let previousTarget = undo.previous else {
                    throw TestError(text: "Cross replacement Undo recovery references missing")
                }
                let occupied = first.root.appendingPathComponent(name)
                let originalBackup = first.root.appendingPathComponent(retained.name)
                let previousBackup = second.root.appendingPathComponent(previousTarget.name)
                let published = second.root.appendingPathComponent(name)
                // An equal-byte occupant is still a different provider object.
                try bytes.write(to: occupied, options: .withoutOverwriting)
                let protected = [occupied, originalBackup, previousBackup, published]
                let originals = try protected.map { try Data(contentsOf: $0) }
                let objectIDs = try protected.map { try fm.attributesOfItem(atPath: $0.path)[.systemFileNumber] as? NSNumber }
                let sourceMutations = first.mutations
                let targetMutations = second.mutations
                try await reject({
                    _ = try await PersistentOnlineUndo.undo(undo, client: second.client(), sourceClient: first.client())
                }, "Cross replacement Undo accepted an equal-byte occupant at the original source")
                try check(first.mutations == sourceMutations && second.mutations == targetMutations,
                          "Occupied source caused a provider mutation during cross replacement Undo")
                try check(try protected.map { try Data(contentsOf: $0) } == originals &&
                          protected.map { try fm.attributesOfItem(atPath: $0.path)[.systemFileNumber] as? NSNumber } == objectIDs,
                          "Occupied source Undo changed a protected object")
                let kept = first.root.appendingPathComponent("CrossReplacement-ExternalOccupant.txt")
                try fm.moveItem(at: occupied, to: kept)
                _ = try await PersistentOnlineUndo.undo(undo, client: second.client(), sourceClient: first.client())
                try check(try Data(contentsOf: kept) == bytes &&
                          fm.attributesOfItem(atPath: kept.path)[.systemFileNumber] as? NSNumber == objectIDs[0],
                          "Retried Undo did not preserve the independent occupant")
                try check(try fm.attributesOfItem(atPath: occupied.path)[.systemFileNumber] as? NSNumber == objectIDs[1] &&
                          fm.attributesOfItem(atPath: published.path)[.systemFileNumber] as? NSNumber == objectIDs[2],
                          "Retried Undo did not restore the original provider objects")
                pass("queued replacing cross-cloud move Undo refuses equal-byte source occupant then restores both originals on retry")
            } else {
                _ = try await PersistentOnlineUndo.undo(undo, client: second.client(), sourceClient: first.client())
            }
            try check(try Data(contentsOf: first.root.appendingPathComponent(name)) == bytes, "cross replace source lost")
            try check(try Data(contentsOf: second.root.appendingPathComponent(name)) == previous, "cross replace previous target lost")
            pass("queued replacing cross-cloud \(moving ? "move" : "copy") preserves exact content and appropriate source/previous-destination Undo ownership")
        }
        do {
            let name = "SameAccountCopy.txt", targetName = "SameAccountCopy-result.txt", bytes = Data("same account historical copy".utf8)
            try bytes.write(to: first.root.appendingPathComponent(name))
            let client = first.client(), item = try await client.children(of: nil).first { $0.name == name }!
            let job = try await PendingCrossCloudMove.prepare(item, source: client, target: client, parent: nil, name: targetName,
                sourceLocation: "Owned:/" + name, destinationLocation: "Owned:/" + targetName, move: false, root: roots.crossMoves)
            let q = try queue("same-account-copy"), request = try await adapter.request(.crossMove(job))
            try check(request.kind == .crossCopy && request.bindings.count == 1, "Same-account copy failed distinct kind/binding deduplication")
            let id = try q.enqueue(request)
            try await wait { q.snapshot().first { $0.id == id }?.state == .completed }
            guard case .cloud(let record) = try q.result(id)!.operations[0], let undo = record.undo else { throw TestError(text: "Same-account copy Undo absent") }
            try check(record.actionKey == "copy" && undo.sourceRestore == nil && Data(contentsOf: first.root.appendingPathComponent(name)) == bytes &&
                Data(contentsOf: first.root.appendingPathComponent(targetName)) == bytes, "Same-account copy changed its source or lost exact destination")
            try await adapter.commitCompleted(q, id: id) { _, _ in }
            _ = try await PersistentOnlineUndo.undo(undo, client: client)
            try check(!fm.fileExists(atPath: first.root.appendingPathComponent(targetName).path) && Data(contentsOf: first.root.appendingPathComponent(name)) == bytes,
                "Same-account copy Undo touched its source")
            pass("same-account queued cloud copy uses one binding, exact destination bytes and target-only Undo")
        }
        do {
            let job = try await upload("Alias-revalidation.txt", "owned alias drift source")
            let physical = "gdrive:" + String(repeating: "d", count: 64)
            first.storageAliases = [.init(namespace: physical, components: [], relative: [])]
            defer { first.storageAliases = nil }
            let resolver = CommanderTransferClientFactory(clouds: { [first.profile] }, remotes: { [] }, nativeID: { "" }, cloudBrowser: { _ in first.client() })
            let executor = CloudTransferCheckpoints(roots: roots, client: resolver.client, reservation: resolver.storageReservations)
            let request = try await executor.request(.upload(job)), mutations = first.mutations
            try check(request.remote.count == 2, "Checkpoint admission omitted shared namespace")
            let q = try CloudTransferQueue(directory: root.appendingPathComponent("queue-alias-drift"), validateBindings: { bindings in
                try await executor.validateBindings(bindings)
                first.storageAliases = [.init(namespace: "gdrive:" + String(repeating: "e", count: 64), components: [], relative: [])]
            }, execute: executor.execute)
            _ = try q.enqueue(request)
            try await wait { q.snapshot().first?.state == .failed }
            try check(first.mutations == mutations && q.snapshot()[0].request.remote == request.remote, "Alias drift mutated provider or adopted new claims")
            try check(try PendingCloudUpload.pending(root: roots.uploads).contains { $0.id == job.id }, "Failed alias revalidation lost checkpoint")
            pass("changed shared namespace before execution refuses actual Pending mutation, preserves original claims and retains recovery checkpoint")
        }
        print("PASS CLOUD_CHECKPOINT_TOTAL \(count); synthetic local transport only; fixture retained; no real accounts or files touched")
    }
}
