import UIKit
import ZIPFoundation
import UniformTypeIdentifiers
import ImageIO
import QuickLook
import AVKit
import QuickLookThumbnailing
#if targetEnvironment(macCatalyst)
import Darwin
#endif
#if !targetEnvironment(macCatalyst)
import PhotosUI
import MediaPlayer
#endif

extension ViewController {
    func runFileOperation(sourcePane: CommanderPane, targetDirectory: FileEntry) {
#if targetEnvironment(macCatalyst)
        let targetBrowser = [leftPane, rightPane].compactMap { $0 }.first { $0.currentDirectory === targetDirectory }?.onlineBrowser
        if let source = sourcePane.onlineBrowser {
            if let targetBrowser { targetBrowser.receiveOnline(source.selection, move: moveMode) }
            else { exportOnlineSelection(source.selection, to: targetDirectory, move: moveMode) }
            return
        }
        if let targetBrowser {
            let entries = sourcePane.selectedEntries()
            guard entries.allSatisfy({ $0.isPhysical() }) else { updateGlobalStatus(L10n.get("zip_read_only")); return }
            targetBrowser.receiveLocal(entries.map(\.url), move: moveMode); return
        }
#endif
        if sourcePane.selectedKeys.isEmpty {
            updateGlobalStatus(L10n.get("no_file_selected"))
            return
        }
        
        runFileOperation(sources: sourcePane.selectedEntries(), sourcePane: sourcePane,
                         targetDirectory: targetDirectory, move: moveMode)
    }

    func receiveExternalDrop(providers: [NSItemProvider], targetDirectory: FileEntry, forceCopy: Bool = false,
                             moveOverride: Bool? = nil, binding: FileDropDestination? = nil) {
#if targetEnvironment(macCatalyst)
        prepareExternalDrop(targetDirectory: targetDirectory, requestedMove: !forceCopy && (moveOverride ?? moveMode),
                            binding: binding) { providers }
#else
        guard !externalDropInProgress, !fileOperationInProgress, presentedViewController == nil,
              targetDirectory.canWriteDirectory() else { return }
        guard let destination = FileDropDestination(targetDirectory.url) else {
            updateGlobalStatus(L10n.get("target_not_writable"))
            return
        }
        externalDropInProgress = true
        loadExternalDrop(providers, targetDirectory: targetDirectory, destination: destination,
                         requestedMove: !forceCopy && (moveOverride ?? moveMode))
#endif
    }

#if targetEnvironment(macCatalyst)
    func receiveNativeFileDrop(_ urls: [URL], targetDirectory: FileEntry, move: Bool, binding: FileDropDestination?) {
        prepareExternalDrop(targetDirectory: targetDirectory, requestedMove: move, binding: binding) {
            urls.map { FileDropTransfer.provider(for: $0) }
        }
    }

    func prepareExternalDrop(targetDirectory: FileEntry, requestedMove: Bool, binding: FileDropDestination?,
                                     providers: @escaping () -> [NSItemProvider]) {
        guard !externalDropInProgress, !fileOperationInProgress, !operationInProgress,
              presentedViewController == nil, targetDirectory.isPhysical() else { return }
        externalDropInProgress = true
        fileOperationInProgress = true
        updateGlobalStatus(L10n.get("transfer_preparing_paths"))
        let target = targetDirectory.url
        let finish = { [weak self] in
            self?.fileOperationInProgress = false
            self?.externalDropInProgress = false
        }
#if DEBUG
        let fixture = CommanderRuntimeHooks.isMacUITestHost &&
            ProcessInfo.processInfo.arguments.contains("--mac-parity-drop-admission") ? AppDelegate.macUITestRoot : nil
#endif
        prepareFileAccess(cancelled: finish, read: { cancellation in
            guard let destination = binding ?? FileDropDestination(target) else {
                throw FileDropTransfer.error(L10n.get("target_not_writable"))
            }
#if DEBUG
            if let fixture, target.path == fixture.appendingPathComponent("Right").path {
                try Self.holdFilePreparation(in: fixture, hold: "HoldDropAdmission.txt", ready: "DropAdmissionReady.txt")
            }
#endif
            try cancellation.check()
            guard destination.isCurrent else { throw FileDropTransfer.Failure.destinationChanged }
            guard FileEntry.allowsWriting(to: target) else {
                let key = CommanderFileProperties.isReadOnlyFileSystem(at: target) ? "mobile_error_readonly" : "target_not_writable"
                throw FileDropTransfer.error(L10n.get(key))
            }
            try cancellation.check()
            let batch = providers()
            guard destination.isCurrent else { throw FileDropTransfer.Failure.destinationChanged }
            return (destination, batch)
        }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let (destination, batch)):
                self.fileOperationInProgress = false
                self.loadExternalDrop(batch, targetDirectory: targetDirectory, destination: destination,
                                      requestedMove: requestedMove)
            case .failure(let error):
                finish()
                if let failure = error as? FileDropTransfer.Failure {
                    self.updateGlobalStatus(L10n.get(failure.rawValue))
                } else { self.updateGlobalStatus(error.localizedDescription) }
            }
        }
    }
#endif

    func loadExternalDrop(_ providers: [NSItemProvider], targetDirectory: FileEntry,
                                  destination dropDestination: FileDropDestination, requestedMove: Bool) {
        updateGlobalStatus(L10n.get("drop_loading"))
        FileDropTransfer.load(providers, destination: dropDestination) { [weak self] result in
            guard let self else {
                if case .success(let batch) = result { batch.releaseResources() }
                return
            }
            switch result {
            case .failure(let error):
                self.externalDropInProgress = false
                if let failure = error as? FileDropTransfer.Failure {
                    self.updateGlobalStatus(L10n.get(failure.rawValue))
                } else {
                    self.updateGlobalStatus(String(format: L10n.get("error_prefix"), HistoryFailure.presentation(error)))
                }
            case .success(let batch):
                if requestedMove && batch.items.contains(where: { !$0.isOriginal }) {
                    batch.releaseResources()
                    self.externalDropInProgress = false
                    self.updateGlobalStatus(L10n.get("drop_original_unavailable"))
                    self.showScrollableDialog(title: L10n.get("operation_mode_move"), message: L10n.get("drop_original_unavailable"))
                    return
                }
                let items = batch.items
                let dropItems = Dictionary(items.map { ($0.url.path, $0) }, uniquingKeysWith: { first, _ in first })
                self.runFileOperation(sources: items.map { FileEntry(url: $0.url, parent: nil) },
                                      sourcePane: nil, targetDirectory: targetDirectory, move: requestedMove,
                                      allowQueuedExecution: items.allSatisfy(\.isOriginal),
                                      dropDestination: dropDestination, dropItems: dropItems) {
                    // Retain provider resources through conflict prompts and I/O.
                    batch.releaseResources()
                    self.externalDropInProgress = false
                }
            }
        }
    }

    func runFileOperation(sources: [FileEntry], sourcePane: CommanderPane?, targetDirectory: FileEntry,
                          move: Bool, allowQueuedExecution: Bool = true, dropDestination: FileDropDestination? = nil,
                          dropItems: [String: FileDropBatch.Item]? = nil, clipboardPaste: Bool = false,
                          completion: @escaping () -> Void = {}) {
        guard !operationInProgress else { completion(); return }
#if targetEnvironment(macCatalyst)
        if sourcePane?.onlineNavigation != nil || [leftPane, rightPane].contains(where: {
            $0?.onlineNavigation != nil && $0?.currentDirectory === targetDirectory
        }) {
            updateGlobalStatus("OneDrive online: Aktionen → Datei hochladen / Herunterladen")
            completion(); return
        }
#endif
        guard !fileOperationInProgress, presentedViewController == nil else {
            updateGlobalStatus(L10n.get("drop_busy"))
            completion()
            return
        }
        if sources.isEmpty {
            updateGlobalStatus(L10n.get("no_readable_selection"))
            completion()
            return
        }
        guard sources.allSatisfy({ $0.isPhysical() }) else {
            updateGlobalStatus(L10n.get("zip_read_only"))
            completion()
            return
        }

#if targetEnvironment(macCatalyst)
        guard targetDirectory.isPhysical() else {
            updateGlobalStatus(L10n.get("target_not_writable"))
            completion()
            return
        }
        let target = targetDirectory.url
        let urls = sources.map(\.url)
        let queue = allowQueuedExecution ? transferQueue : nil
        let sourceDirectory = sourcePane?.currentDirectory
        let sourceSelection = sourcePane?.selectedKeys
        let clipboardRevision = fileClipboard?.changeCount
        let destinationChanged = dropDestination == nil ? "transfer_destination_changed" : "drop_destination_changed"
        fileOperationInProgress = true
        updateGlobalStatus(L10n.get("transfer_preparing_paths"))
        let finished = { [weak self] in
            self?.fileOperationInProgress = false
            completion()
        }
#if DEBUG
        let fixture = CommanderRuntimeHooks.isMacUITestHost &&
            ProcessInfo.processInfo.arguments.contains("--mac-parity-copy-admission") ? AppDelegate.macUITestRoot : nil
#endif
        prepareFileAccess(cancelled: finished, read: { cancellation in
            guard let binding = dropDestination ?? FileDropDestination(target) else {
                throw FileDropTransfer.error(L10n.get("target_not_writable"))
            }
#if DEBUG
            if let fixture, target.path == fixture.appendingPathComponent("Right").path,
               (try? String(contentsOf: fixture.appendingPathComponent("Owned.scope"), encoding: .utf8)) == "Own copy admission fixture" {
                try Self.holdFilePreparation(in: fixture, hold: "HoldCopyAdmission.txt", ready: "CopyAdmissionReady.txt")
            }
#endif
            try cancellation.check()
            guard binding.isCurrent else {
                throw FileDropTransfer.error(L10n.get(destinationChanged))
            }
            guard FileEntry.allowsWriting(to: target) else {
                let key = CommanderFileProperties.isReadOnlyFileSystem(at: target) ? "mobile_error_readonly" : "target_not_writable"
                throw FileDropTransfer.error(L10n.get(key))
            }
            try cancellation.check()
            if clipboardPaste, !SafeFileOperations.clipboardSourcesAvailable(urls) {
                throw FileDropTransfer.error(L10n.get("clipboard_source_unavailable"))
            }
            guard urls.allSatisfy({ dropItems?[$0.path]?.isCurrent != false }) else {
                throw FileDropTransfer.error(L10n.get("remote_changed"))
            }
            let durable = try queue.flatMap {
                try Self.prepareDurableCopy(urls, to: target, move: move, dropItems: dropItems, queue: $0,
                                           checkCancellation: cancellation.check)
            }
            try cancellation.check()
            let conflicts = try Self.transferConflictCount(urls, target: target, checkCancellation: cancellation.check)
            guard binding.isCurrent else {
                throw FileDropTransfer.error(L10n.get(destinationChanged))
            }
            return (binding, durable, conflicts)
        }) { result in
            switch result {
            case .failure(let error):
                self.updateGlobalStatus(error.localizedDescription)
                finished()
            case .success(let (binding, durable, conflicts)):
                guard !self.operationInProgress, self.presentedViewController == nil else {
                    self.updateGlobalStatus(L10n.get("drop_busy"))
                    finished()
                    return
                }
                let clearSelection = {
                    if sourcePane?.currentDirectory === sourceDirectory, sourcePane?.selectedKeys == sourceSelection {
                        sourcePane?.selectedKeys.removeAll()
                    }
                }
                let clearMoveClipboard = {
                    if move && self.fileClipboard?.changeCount == clipboardRevision { self.fileClipboard = nil }
                }
                let perform = { (replace: Bool) in
                    if let queue, let durable {
                        self.enqueuePreparedCopies(durable, binding: binding, destinationChanged: destinationChanged,
                                                     queue: queue, move: move, replace: replace) { accepted in
                            if accepted {
                                clearMoveClipboard()
                                clearSelection()
                            }
                            finished()
                        }
                    } else {
                        self.executeFileOperation(sourcePane: sourcePane, targetDirectory: targetDirectory,
                            sources: sources, move: move, replace: replace, dropDestination: binding,
                            dropItems: dropItems, completion: finished)
                    }
                }
                let offer = { self.resolveTransferConflict(count: conflicts, perform: perform, finished: finished) }
                // Resuming an existing job retains its original directory
                // identity, destination name and conflict decision.
                if conflicts > 0, dropDestination == nil, dropItems == nil, let queue, let durable {
                    queue.resumeMatchingIntents(sources: durable.sources, destinationParent: durable.parent,
                                                directory: durable.directory, move: move,
                                                selectedSources: durable.identities) { id in
                        guard let id else { offer(); return }
                        clearMoveClipboard()
                        clearSelection()
                        self.focusExistingDurableTransfer(id)
                        finished()
                    }
                } else { offer() }
            }
        }
#else
        guard dropDestination?.isCurrent != false else {
            updateGlobalStatus(L10n.get("drop_destination_changed"))
            completion()
            return
        }
        guard targetDirectory.canWriteDirectory() else {
            updateGlobalStatus(targetDirectory.directoryWriteDenialMessage)
            completion()
            return
        }
        fileOperationInProgress = true
        let finished = {
            self.fileOperationInProgress = false
            completion()
        }
        resolveTransferConflict(count: Self.transferConflictCount(sources.map(\.url), target: targetDirectory.url, checkCancellation: {}), perform: { replace in
            self.executeFileOperation(sourcePane: sourcePane, targetDirectory: targetDirectory, sources: sources,
                move: move, replace: replace, dropDestination: dropDestination, dropItems: dropItems, completion: finished)
        }, finished: finished)
#endif
    }

#if targetEnvironment(macCatalyst)
    func prepareFileAccess<Value>(cancelled: @escaping () -> Void,
                                          read: @escaping (FileOperationCancellation) throws -> Value,
                                          completion: @escaping (Result<Value, Error>) -> Void) {
        guard activeFilePreparations < 4 else {
            completion(.failure(FileDropTransfer.error(L10n.get("drop_busy"))))
            return
        }
        let cancellation = FileOperationCancellation()
        pendingFilePreparation = .init(cancellation: cancellation, finish: cancelled)
        activeFilePreparations += 1
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result {
                try cancellation.check()
                return try read(cancellation)
            }
            DispatchQueue.main.async {
                guard let self else {
                    if !cancellation.isCancelled { cancelled() }
                    return
                }
                self.activeFilePreparations -= 1
                guard self.pendingFilePreparation?.cancellation === cancellation else { return }
                self.pendingFilePreparation = nil
                completion(result)
            }
        }
    }

#if DEBUG
    nonisolated static func holdFilePreparation(in fixture: URL, hold: String, ready: String) throws {
        let gate = fixture.appendingPathComponent(hold)
        guard FileManager.default.fileExists(atPath: gate.path) else { return }
        try Data().write(to: fixture.appendingPathComponent(ready), options: .withoutOverwriting)
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        // Model a syscall whose result arrives after Cancel.
        while FileManager.default.fileExists(atPath: gate.path), ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
    }
#endif

    @objc func cancelPendingFilePreparation() {
        guard let pending = pendingFilePreparation else { return }
        pendingFilePreparation = nil
        pending.cancellation.cancel()
        updateGlobalStatus(L10n.get("history_error_cancelled"))
        pending.finish()
    }
#endif

    nonisolated static func transferConflictCount(_ sources: [URL], target: URL,
                                                          checkCancellation: () throws -> Void = {}) rethrows -> Int {
        try sources.filter { source in
            try checkCancellation()
            let destination = target.appendingPathComponent(source.lastPathComponent)
            return destination.standardizedFileURL != source.standardizedFileURL && FileManager.default.fileExists(atPath: destination.path)
        }.count
    }

    func resolveTransferConflict(count: Int, perform: @escaping (Bool) -> Void, finished: @escaping () -> Void) {
        guard !operationInProgress, presentedViewController == nil else {
            updateGlobalStatus(L10n.get("drop_busy"))
            finished()
            return
        }
        guard count > 0 else { perform(false); return }
        let alert = UIAlertController(
            title: L10n.get("target_exists_title"),
            message: String(format: L10n.get("target_exists_message"), count), preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: L10n.get("replace"), style: .destructive) { _ in perform(true) })
        alert.addAction(UIAlertAction(title: L10n.get("keep"), style: .default) { _ in perform(false) })
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel) { _ in
            self.updateGlobalStatus(L10n.get("history_error_cancelled"))
            finished()
        })
        present(alert, animated: true)
    }

    func executeFileOperation(sourcePane: CommanderPane?, targetDirectory: FileEntry, sources: [FileEntry],
                                      move: Bool, replace: Bool,
                                      dropDestination: FileDropDestination?, dropItems: [String: FileDropBatch.Item]?,
                                      completion: @escaping () -> Void) {
#if targetEnvironment(macCatalyst)
        let reads = move ? [] : sources.map(\.url)
        let writes = (move ? sources.map(\.url) : []) + sources.map { targetDirectory.url.appendingPathComponent($0.name()) }
        guard allowTransferPaths(reading: reads, writing: writes) else { completion(); return }
#endif
        showProgress(String(format: L10n.get(move ? "moving_items" : "copying_items"), sources.count), progress: 0, cancellable: true)
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            let targetURL = targetDirectory.url
            var movedFiles: [FileUndoRecord] = []
            var copiedFiles: [FileUndoRecord] = []
            var failure: Error?
            if dropDestination?.isCurrent == false {
                failure = FileDropTransfer.error(L10n.get("drop_destination_changed"))
            } else if !sources.allSatisfy({ dropItems?[$0.url.path]?.isCurrent != false }) {
                failure = FileDropTransfer.error(L10n.get("remote_changed"))
            }

            for (index, source) in sources.enumerated() {
                guard failure == nil else { break }
                let sourceURL = source.url
                let preferred = targetURL.appendingPathComponent(sourceURL.lastPathComponent)
                if sourceURL.standardizedFileURL == preferred.standardizedFileURL { continue }
                let sourcePath = sourceURL.resolvingSymlinksInPath().path
                let targetPath = targetURL.resolvingSymlinksInPath().path
                if source.isPhysicalDirectory() && (targetPath == sourcePath || targetPath.hasPrefix(sourcePath + "/")) {
                    failure = NSError(domain: "OpenCommander", code: 1, userInfo: [NSLocalizedDescriptionKey: String(format: L10n.get("cannot_copy_into_self"), source.name())])
                    break
                }
                var destination = preferred
                var replacedBackup: URL?
                do {
                    try self.operationCancellation.check()
                    guard dropDestination?.isCurrent != false else {
                        throw FileDropTransfer.error(L10n.get("drop_destination_changed"))
                    }
                    guard dropItems?[sourceURL.path]?.isCurrent != false else {
                        throw FileDropTransfer.error(L10n.get("remote_changed"))
                    }
                    if SafeFileOperations.exists(preferred) {
                        if replace && move {
                            let backupRoot = targetURL.appendingPathComponent(".OpenCommanderUndo-\(UUID().uuidString)", isDirectory: true)
                            try fm.createDirectory(at: backupRoot, withIntermediateDirectories: false)
                            let backup = backupRoot.appendingPathComponent(preferred.lastPathComponent)
                            try fm.moveItem(at: preferred, to: backup)
                            replacedBackup = backup
                        } else if !replace {
                            destination = self.uniqueURL(in: targetURL, name: preferred.lastPathComponent)
                        }
                    }
                    if move {
                        try fm.moveItem(at: sourceURL, to: destination)
                        movedFiles.append(FileUndoRecord(source: sourceURL, destination: destination, replacedBackup: replacedBackup))
                    } else {
#if targetEnvironment(macCatalyst)
                        let recoveryRoot = HostFileSystem.isCloudStorage(destination) ? try SafeFileOperations.privateRecoveryRoot() : nil
#else
                        let recoveryRoot: URL? = nil
#endif
                        replacedBackup = try SafeFileOperations.copyReplacing(
                            source: sourceURL, destination: destination, replace: replace, recoveryRoot: recoveryRoot,
                            copy: self.operationCancellation.copy)
                        copiedFiles.append(FileUndoRecord(source: sourceURL, destination: destination, replacedBackup: replacedBackup))
                    }
                } catch {
                    failure = error
                    if let replacedBackup {
                        do {
                            guard !SafeFileOperations.exists(preferred) else { throw SafeFileOperations.conflict(preferred) }
                            try fm.moveItem(at: replacedBackup, to: preferred)
                        } catch {
                            failure = NSError(domain: "OpenCommander.FileSafety", code: 2,
                                              userInfo: [NSLocalizedDescriptionKey:
                                                L10n.get("recovery_retained", replacedBackup.path) + "\n" + error.localizedDescription])
                        }
                    }
                    break
                }
                let progress = Int((Double(index + 1) / Double(max(1, sources.count))) * 100)
                DispatchQueue.main.async { self.updateProgress(progress: progress) }
            }

#if targetEnvironment(macCatalyst)
            let completedFiles = move ? movedFiles : copiedFiles
            let externalSynchronizationUnverified = failure == nil && completedFiles.contains {
                SafeFileOperations.maySynchronizeExternally($0.destination)
            }
#endif
            DispatchQueue.main.async {
                if move && !movedFiles.isEmpty { self.operationHistory.append(.move(files: movedFiles)) }
                if !move && !copiedFiles.isEmpty { self.operationHistory.append(.copy(files: copiedFiles)) }
                self.refreshAllPanes(clearSelectionIn: sourcePane.map { [$0] } ?? [])
                if let failure {
                    #if targetEnvironment(macCatalyst)
                    self.finishProgress(String(format: L10n.get("error_prefix"), failure.localizedDescription))
#else
                    let detail = (failure as NSError).domain.hasPrefix("OpenCommander") || (failure as NSError).code == NSUserCancelledError ? failure.localizedDescription : L10n.get(MobileStorageIssue.key(for: failure))
                    self.finishProgress(String(format: L10n.get("error_prefix"), detail))
#endif
                } else {
                    let count = move ? movedFiles.count : copiedFiles.count
                    let message = String(format: L10n.get(move ? "moved_items" : "copied_items"), count)
#if targetEnvironment(macCatalyst)
                    self.finishProgress(externalSynchronizationUnverified
                        ? "\(message) · \(L10n.get("transfer_external_sync_unverified"))"
                        : message)
#else
                    self.finishProgress(message)
#endif
                }
                completion()
            }
        }
    }
}
