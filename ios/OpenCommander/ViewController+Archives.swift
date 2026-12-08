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
    @objc func extractSelection() {
        guard !operationInProgress, let pane = activePane else { return }
        let target = pane === leftPane ? rightPane! : leftPane!
#if targetEnvironment(macCatalyst)
        if target.onlineNavigation != nil && target.onlineBrowser == nil {
            updateGlobalStatus(L10n.get("target_not_writable")); return
        }
        if let browser = pane.onlineBrowser {
            if let other = target.onlineBrowser {
                guard let destination = other.archiveDestination() else {
                    updateGlobalStatus(L10n.get("target_not_writable")); return
                }
                browser.extractOnlineSelection(to: destination)
            } else {
                let directory = target.currentDirectory!
                guard directory.canWriteDirectory(), let binding = FileDropDestination(directory.url) else {
                    updateGlobalStatus(directory.directoryWriteDenialMessage); return
                }
                browser.extractOnlineSelection(to: .fileSystem(directory.url, binding))
            }
            return
        }
        if pane.onlineNavigation != nil { return }
#endif
        let selected = pane.selectedEntries()
        let source = selected.first ?? pane.currentDirectory!
        let archiveURL = source.url
        guard source.zipPath != nil || source.isZipArchive() else {
            updateGlobalStatus(L10n.get("extract_archive")); return
        }
        let prefixes = selected.compactMap { $0.zipPath }
        let currentPrefix = pane.currentDirectory.zipPath ?? ""
#if targetEnvironment(macCatalyst)
        if let other = target.onlineBrowser {
            guard let destination = other.archiveDestination() else {
                updateGlobalStatus(L10n.get("target_not_writable")); return
            }
            other.extractLocalArchive(source, prefixes: prefixes.isEmpty && !currentPrefix.isEmpty ? [currentPrefix] : prefixes,
                                      to: destination)
            return
        }
#endif
        guard target.currentDirectory.canWriteDirectory() else {
            updateGlobalStatus(target.currentDirectory.directoryWriteDenialMessage); return
        }
        let targetURL = target.currentDirectory.url
#if targetEnvironment(macCatalyst)
        guard allowTransferPaths(reading: [archiveURL], writing: [targetURL]) else { return }
        guard let targetBinding = FileDropDestination(targetURL) else {
            updateGlobalStatus(L10n.get("transfer_destination_changed")); return
        }
#endif
        showProgress(L10n.get("extract_archive"), progress: 0, cancellable: true)
        let coordinator = NSFileCoordinator()
        operationReadCoordinator = coordinator
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            var records: [FileUndoRecord] = []
            var failure: Error?
            var extractionStage = "coordinate"
            do {
                func checkDestination() throws {
                    try self.operationCancellation.check()
#if targetEnvironment(macCatalyst)
                    guard targetBinding.isCurrent else { throw CommanderArchiveFailure.destinationChanged }
#endif
                }
                func publishExtractedItems(_ archiveURL: URL, stagedAt staging: URL) throws {
                    // Match the desktop reference: publish the selected
                    // top-level entries, not an extra archive-name wrapper.
                    // Conflicts keep both; partial publication remains undoable.
                    let children = try fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
                        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                    for child in children {
                        try checkDestination()
                        let published = self.uniqueURL(in: targetURL, name: child.lastPathComponent)
#if targetEnvironment(macCatalyst)
                        if try !targetBinding.moveFromSameVolume(child, to: published) {
                            // Some target volumes cannot provide a replacement directory.
                            // Stage the cross-volume copy next to its final name before publishing it.
                            try checkDestination()
                            let content = try SafeFileOperations.snapshot(child, contentOnly: true,
                                checkCancellation: self.operationCancellation.check)
                            try checkDestination()
                            _ = try SafeFileOperations.copyReplacing(source: child, destination: published, replace: false,
                                copy: { source, payload in
                                    try checkDestination()
                                    try fm.copyItem(at: source, to: payload)
                                    guard try SafeFileOperations.snapshot(payload, rootName: source.lastPathComponent,
                                        contentOnly: true, checkCancellation: self.operationCancellation.check) == content else {
                                        throw SafeFileOperations.conflict(published)
                                    }
                                },
                                publish: { payload, destination in
                                    try checkDestination()
                                    if try !targetBinding.moveFromSameVolume(payload, to: destination) {
                                        try checkDestination()
                                        try fm.moveItem(at: payload, to: destination)
                                    }
                                })
                        }
#else
                        try fm.moveItem(at: child, to: published)
#endif
                        let record = FileUndoRecord(source: archiveURL, destination: published, replacedBackup: nil)
#if targetEnvironment(macCatalyst)
                        record.displaySource = source.onlineArchive?.location
#endif
                        records.append(record)
                    }
                }
                func extractCoordinated(_ archiveURL: URL) throws {
                    try checkDestination()
                    let staging: URL
#if targetEnvironment(macCatalyst)
                    // Keep decompression outside the selected directory so moving
                    // that directory cannot redirect member writes or cleanup.
                    let workspace: URL
                    if let replacement = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                     appropriateFor: targetURL, create: true) {
                        workspace = replacement
                    } else {
                        workspace = fm.temporaryDirectory.appendingPathComponent("OpenCommanderExtract-\(UUID().uuidString)", isDirectory: true)
                        try fm.createDirectory(at: workspace, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
                    }
                    defer { try? fm.removeItem(at: workspace) }
                    staging = workspace.appendingPathComponent("contents", isDirectory: true)
#else
                    staging = targetURL.appendingPathComponent(".OpenCommanderExtract-\(UUID().uuidString)")
#endif
                    extractionStage = "read-" + archiveURL.pathExtension.lowercased()
#if targetEnvironment(macCatalyst)
                if archiveURL.pathExtension.lowercased() != "zip" {
                    let selectedPrefixes = prefixes.isEmpty && !currentPrefix.isEmpty ? [currentPrefix] : prefixes
                    try CommanderNativeArchive.extract(archiveURL, prefixes: selectedPrefixes, to: staging,
                        checkCancellation: self.operationCancellation.check, progress: { completed, count in
                            DispatchQueue.main.async { self.updateProgress(progress: completed * 100 / max(1, count)) }
                        })
                    extractionStage = "publish-native"
                    try publishExtractedItems(archiveURL, stagedAt: staging)
                    return
                }
#endif
#if targetEnvironment(macCatalyst)
                // Reject encrypted or unsupported ZIP members even if the ZIP
                // library would omit them from its iterator as if absent.
                let members = try CommanderNativeArchive.members(archiveURL, checkCancellation: self.operationCancellation.check)
                guard !members.isEmpty else { throw CommanderArchiveFailure.empty }
#endif
                guard let archive = Archive(url: archiveURL, accessMode: .read) else { throw CocoaError(.fileReadCorruptFile) }
                var limits = SafeArchiveLimits()
                var entries: [Entry] = []
                for item in archive {
                    try self.operationCancellation.check()
                    try limits.include(path: item.path, size: UInt64(item.uncompressedSize), symbolicLink: item.type == .symlink)
                    let matches = !prefixes.isEmpty ? prefixes.contains { item.path == $0 || item.path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") } :
                        (currentPrefix.isEmpty || item.path.hasPrefix(currentPrefix))
                    if matches { entries.append(item) }
                }
                guard !entries.isEmpty else { throw CocoaError(.fileReadNoSuchFile) }
                try fm.createDirectory(at: staging, withIntermediateDirectories: false)
                defer { try? fm.removeItem(at: staging) }
                for (index, item) in entries.enumerated() {
                    try self.operationCancellation.check()
                    let destination = try SafeArchiveLimits.outputURL(for: item.path, in: staging)
                    if item.type == .directory {
                        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
                    } else {
                        guard !SafeFileOperations.exists(destination) else { throw SafeFileOperations.conflict(destination) }
                        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                        let handle = fm.createFile(atPath: destination.path, contents: nil)
                        guard handle else { throw CocoaError(.fileWriteUnknown) }
                        let output = try FileHandle(forWritingTo: destination)
                        defer { try? output.close() }
                        var written: UInt64 = 0
                        let checksum = try archive.extract(item) { data in
                            try self.operationCancellation.check()
                            guard UInt64(data.count) <= item.uncompressedSize - written else { throw CocoaError(.fileReadCorruptFile) }
                            written += UInt64(data.count)
                            try output.write(contentsOf: data)
                        }
                        guard checksum == item.checksum, written == item.uncompressedSize else { throw CocoaError(.fileReadCorruptFile) }
                        if let modified = item.fileAttributes[.modificationDate] as? Date {
                            try fm.setAttributes([.modificationDate: modified], ofItemAtPath: destination.path)
                        }
                    }
                    DispatchQueue.main.async { self.updateProgress(progress: (index + 1) * 100 / entries.count) }
                }
                extractionStage = "publish-zip"
                try publishExtractedItems(archiveURL, stagedAt: staging)
                }
                var coordinationError: NSError?
                var result: Result<Void, Error>?
                coordinator.coordinate(readingItemAt: archiveURL, options: .withoutChanges, error: &coordinationError) { readable in
                    result = Result { try extractCoordinated(readable) }
                }
                if let coordinationError { throw coordinationError }
                guard let result else { throw CocoaError(.fileReadUnknown) }
                try result.get()
            } catch {
                failure = error
                let diagnostic = error as NSError
                NSLog("OpenCommander archive extraction failed: %@ %@ %ld %@", extractionStage, diagnostic.domain, diagnostic.code,
                      diagnostic.userInfo[NSDebugDescriptionErrorKey] as? String ?? "")
            }
            DispatchQueue.main.async {
                if !records.isEmpty { self.operationHistory.append(.copy(files: records)) }
                self.refreshAllPanes(clearSelectionIn: [])
                self.finishProgress(failure.map(CommanderArchiveFailure.presentation) ?? L10n.get("extract_complete"))
            }
        }
    }

    @objc func toggleOperationMode(_ sender: UIButton) {
        moveMode.toggle()
        let title = L10n.get(moveMode ? "operation_mode_move" : "operation_mode_copy")
        sender.setTitle(title, for: .normal)
        sender.isSelected = moveMode
        sender.accessibilityValue = title
        if moveMode {
            sender.accessibilityTraits.insert(.selected)
        } else {
            sender.accessibilityTraits.remove(.selected)
        }
        sender.superview?.invalidateIntrinsicContentSize()
        sender.superview?.setNeedsLayout()
        updateGlobalStatus(L10n.get(moveMode ? "operation_mode_move_active" : "operation_mode_copy_active"))
    }
}

extension ViewController {
    func archiveName(for sources: [FileEntry]) -> String {
        let base: String
        if sources.count == 1 {
            let source = sources[0]
            base = source.isPhysicalDirectory()
                ? source.name()
                : (source.name() as NSString).deletingPathExtension
        } else {
            base = sources[0].url.deletingLastPathComponent().lastPathComponent
        }
        return (base.isEmpty ? "Archive" : base) + ".zip"
    }

    @objc func createZipFromCurrentSelection() {
        // ZIP uses one pane, matching Android; selections in the other pane
        // must not unexpectedly add unrelated files to the archive.
        guard !operationInProgress, presentedViewController == nil else { return }
#if targetEnvironment(macCatalyst)
        if let browser = activePane?.onlineBrowser { browser.zipOnlineSelection(); return }
#endif
        let pane = activePane ?? leftPane
        let sources = pane?.selectedEntries() ?? []
        if sources.isEmpty {
            updateGlobalStatus(L10n.get("zip_no_selection"))
            return
        }
        guard sources.allSatisfy({ $0.isPhysical() }) else {
            updateGlobalStatus(L10n.get("zip_read_only"))
            return
        }
#if targetEnvironment(macCatalyst)
        guard let bridge = DesktopBridge.shared else {
            updateGlobalStatus(L10n.get("desktop_bridge_unavailable"))
            return
        }
        bridge.chooseArchiveDestination(name: archiveName(for: sources),
            directory: pane?.currentDirectory.url ?? HostFileSystem.downloadsDirectory,
            title: L10n.get("zip_save_title")) { [weak self] destination in
            guard let self, let destination else { return }
            guard !sources.contains(where: { $0.url.standardizedFileURL == destination.standardizedFileURL }) else {
                self.updateGlobalStatus(L10n.get("zip_source_destination")); return
            }
            self.performZipCreation(sources: sources, pane: pane, destination: destination)
        }
#else
        performZipCreation(sources: sources, pane: pane, destination: nil)
#endif
    }

    func performZipCreation(sources: [FileEntry], pane: CommanderPane?, destination: URL?) {
#if targetEnvironment(macCatalyst)
        guard allowTransferPaths(reading: sources.map(\.url), writing: destination.map { [$0] } ?? []) else { return }
#endif
        let panes = pane.map { [$0] } ?? []
        let archiveProgress = Progress(totalUnitCount: 0)
        showProgress(String(format: L10n.get("zip_creating"), sources.count), progress: 0,
                     cancellable: true, onCancel: { archiveProgress.cancel() })
        
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            let parentDir = sources.first!.url.deletingLastPathComponent()
            let documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let stagingDirectory = fm.temporaryDirectory.appendingPathComponent("OpenCommanderZIP-\(UUID().uuidString)", isDirectory: true)
            defer { try? fm.removeItem(at: stagingDirectory) }

            do {
                // Snapshot input names before creating any output. In particular,
                // zipping Documents into Documents must never include the new ZIP.
                var entries: [(path: String, url: URL)] = []
                var pending = sources.map { (path: $0.name(), url: $0.url) }
                var limits = SafeArchiveLimits()
                while let entry = pending.popLast() {
                    try self.operationCancellation.check()
                    let metadata = try HostFileSystem.coordinatedRead(at: entry.url) { url -> (URLResourceValues, [String]) in
                        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
                        let children = values.isDirectory == true && values.isSymbolicLink != true
                            ? try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil).map(\.lastPathComponent) : []
                        return (values, children)
                    }
                    try limits.include(path: entry.path, size: UInt64(max(0, metadata.0.isDirectory == true ? 0 : (metadata.0.fileSize ?? 0))),
                        symbolicLink: metadata.0.isSymbolicLink == true)
                    entries.append(entry)
                    if metadata.0.isDirectory == true {
                        for name in metadata.1 {
                            // Build archive paths from names, never by subtracting
                            // /var vs /private/var filesystem URL prefixes.
                            pending.append((entry.path + "/" + name, entry.url.appendingPathComponent(name)))
                        }
                    }
                }
                try fm.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
                let stagedArchive = stagingDirectory.appendingPathComponent("archive.zip")
                try autoreleasepool {
                    let archive = try Archive(url: stagedArchive, accessMode: .create, pathEncoding: nil)
                    for (index, entry) in entries.enumerated() {
                        try self.operationCancellation.check()
                        // Keep the actual source URL separate from the ZIP entry name.
                        try HostFileSystem.coordinatedRead(at: entry.url) { url in
                            try archive.addEntry(with: entry.path, fileURL: url, compressionMethod: .deflate, progress: archiveProgress)
                        }
                        let progress = Int(Double(index + 1) / Double(entries.count) * 100)
                        DispatchQueue.main.async { self.updateProgress(progress: progress) }
                    }
                }
                func publish(in directory: URL) throws -> URL {
                    let destination = self.uniqueURL(in: directory, name: self.archiveName(for: sources))
                    try self.operationCancellation.check()
                    // Publish only a complete archive; failed provider writes or a
                    // full destination leave no partial final ZIP behind.
                    _ = try SafeFileOperations.copyReplacing(source: stagedArchive, destination: destination,
                        replace: false, copy: self.operationCancellation.copy)
                    return destination
                }
                func isWritePermissionError(_ error: NSError) -> Bool {
                    if error.domain == NSCocoaErrorDomain &&
                        [CocoaError.Code.fileWriteNoPermission.rawValue, CocoaError.Code.fileWriteVolumeReadOnly.rawValue].contains(error.code) {
                        return true
                    }
                    if error.domain == NSPOSIXErrorDomain && [1, 13, 30].contains(error.code) { return true }
                    return (error.userInfo[NSUnderlyingErrorKey] as? NSError).map(isWritePermissionError) ?? false
                }
                let archiveURL: URL
                let usedDocuments: Bool
                var replacedBackup: URL?
                if let destination {
                    var coordinationError: NSError?
                    var result: Result<URL?, Error>?
                    NSFileCoordinator().coordinate(writingItemAt: destination, options: .forReplacing, error: &coordinationError) { url in
                        result = Result { try SafeFileOperations.copyReplacing(source: stagedArchive, destination: url,
                            replace: SafeFileOperations.exists(url)) }
                    }
                    if let coordinationError { throw coordinationError }
                    guard let result else { throw CocoaError(.fileWriteUnknown) }
                    replacedBackup = try result.get()
                    archiveURL = destination
                    usedDocuments = false
                } else { do {
                    archiveURL = try publish(in: parentDir)
                    usedDocuments = false
                } catch {
                    guard isWritePermissionError(error as NSError),
                          parentDir.resolvingSymlinksInPath() != documents.resolvingSymlinksInPath() else { throw error }
                    // iOS forbids creating Documents.zip beside Documents at the
                    // container root. Publish it inside the writable Documents folder.
                    archiveURL = try publish(in: documents)
                    usedDocuments = true
                } }
                let record = FileUndoRecord(source: archiveURL, destination: archiveURL, replacedBackup: replacedBackup)
                DispatchQueue.main.async {
                    self.operationHistory.append(.zip(record: record))
                    if usedDocuments { pane?.openDirectory(FileEntry(url: documents, parent: nil)) }
                    self.refreshAllPanes(clearSelectionIn: panes)
                    let location = usedDocuments ? "/Documents/" + archiveURL.lastPathComponent : archiveURL.lastPathComponent
                    self.finishProgress(String(format: L10n.get("zip_created"), location))
                }
            } catch {
                DispatchQueue.main.async {
                    #if targetEnvironment(macCatalyst)
                    self.finishProgress(String(format: L10n.get("zip_failed"), error.localizedDescription))
#else
                    let issue: Error = archiveProgress.isCancelled || self.operationCancellation.isCancelled ? CocoaError(.userCancelled) : error
                    self.finishProgress(String(format: L10n.get("zip_failed"), L10n.get(MobileStorageIssue.key(for: issue))))
#endif
                }
            }
        }
    }
    
    @objc func undoLastOperation() {
        // Toolbar / Cmd-Z follow the shared chronological history, not whichever
        // pane still has focus after a cross-backend transfer. Provider-specific
        // menu actions can still use undoLatestCloudOperation explicitly.
        if let index = operationHistory.lastIndex(where: { operation in
            switch operation {
            case .cloud(let record):
#if targetEnvironment(macCatalyst)
                return record.canUndo
#else
                return false
#endif
            case .copy(let records), .move(let records), .delete(let records): return records.contains { !$0.completed }
            case .zip(let record), .rename(let record): return !record.completed
            }
        }) {
            undoOperation(at: index)
        } else { updateGlobalStatus(L10n.get("undo_empty")) }
    }

#if targetEnvironment(macCatalyst)
    func undoLatestCloudOperation(endpoint: String) {
        if let index = operationHistory.lastIndex(where: {
            if case .cloud(let record) = $0 { return record.undo?.endpoint == endpoint && record.canUndo }
            return false
        }) { undoOperation(at: index) }
        else { updateGlobalStatus(L10n.get("undo_empty")) }
    }
    func undoCloudOperation(at index: Int, record: CloudOperationRecord) {
        let indices = record.archiveGroup.map { group in
            operationHistory.indices.reversed().filter { candidateIndex in
                guard case .cloud(let candidate) = operationHistory[candidateIndex] else { return false }
                return candidate.archiveGroup == group
            }
        } ?? [index]
        let targets = indices.compactMap { candidateIndex -> (Int, CloudOperationRecord, CloudUndoPayload)? in
            guard case .cloud(let candidate) = operationHistory[candidateIndex],
                  candidate.canUndo, let payload = candidate.undo else { return nil }
            return (candidateIndex, candidate, payload)
        }
        guard !targets.isEmpty else { return }
        for (_, _, payload) in targets {
            if let source = payload.localSourceRestore,
               !allowTransferPaths(reading: [URL(fileURLWithPath: source.recovery)], writing: [URL(fileURLWithPath: source.original)]) { return }
            if let data = payload.localCopyUndo {
                guard let local = try? JSONDecoder().decode(FileUndoRecord.self, from: data),
                      allowTransferPaths(writing: [local.destination]) else { return }
            }
        }
        showProgress(String(format: L10n.get("undo_progress"), record.displayAction), progress: 0, cancellable: true, indeterminate: true,
            onCancel: { [weak self] in self?.cloudUndoTask?.cancel() })
        cloudUndoTask = Task { [weak self] in
            guard let self else { return }
            defer { self.cloudUndoTask = nil }
            var currentTarget: (index: Int, record: CloudOperationRecord)?
            do {
                try self.requireDurableOperationHistory()
                for (index, candidate, payload) in targets {
                    try Task.checkCancellation()
                    currentTarget = (index, candidate)
                    let client = try PersistentOnlineUndo.client(payload.endpoint)
                    let retained = try await PersistentOnlineUndo.undo(payload, client: client, persistDownloadUndo: { checkpoint in
                        guard self.operationHistory.indices.contains(index), case .cloud(var current) = self.operationHistory[index],
                              current.identifier == candidate.identifier, current.canUndo, current.undo == payload else {
                            throw CloudConnection.failure("cloud_undo_changed")
                        }
                        current.undo = checkpoint
                        self.operationHistory[index] = .cloud(record: current)
                        try self.requireDurableOperationHistory()
                    })
                    guard self.operationHistory.indices.contains(index), case .cloud(var current) = self.operationHistory[index],
                          current.identifier == candidate.identifier else { throw CloudConnection.failure("cloud_undo_changed") }
                    current.markUndoCompleted()
                    self.operationHistory[index] = .cloud(record: current)
                    if let retained {
                        var recovery = CloudOperationRecord(action: L10n.get("remote_recovery"), source: candidate.destination, destination: retained, actionKey: "remote_recovery")
                        recovery.identifier = UUID().uuidString; self.operationHistory.append(.cloud(record: recovery))
                    }
                    try self.requireDurableOperationHistory()
                    currentTarget = nil
                }
                self.finishProgress(String(format: L10n.get("undo_done"), 1))
            } catch {
                if let target = currentTarget, self.operationHistory.indices.contains(target.index),
                   case .cloud(var current) = self.operationHistory[target.index], current.identifier == target.record.identifier,
                   current.canUndo {
                    current.failure = HistoryFailure(error)
                    let key = (error as NSError).localizedDescription
                    current.failureKey = L10n.strings.values.contains(where: { $0[key] != nil }) ? key : nil
                    self.operationHistory[target.index] = .cloud(record: current)
                }
                self.finishProgress(String(format: L10n.get("undo_failed"), (error as NSError).domain == "OpenCommander.Cloud" ? L10n.get((error as NSError).localizedDescription) : HistoryFailure(error).message))
            }
            self.refreshAllPanes(clearSelectionIn: [])
        }
    }
#endif

    func undoOperation(at index: Int) {
        guard !operationInProgress else { return }
        guard !renameRecoveryInProgress else { updateGlobalStatus(L10n.get("rename_recovery_loading")); return }
        guard operationHistory.indices.contains(index) else {
            updateGlobalStatus(L10n.get("undo_empty"))
            return
        }
        let lastOp = operationHistory[index]
        if case .cloud(let record) = lastOp {
#if targetEnvironment(macCatalyst)
            undoCloudOperation(at: index, record: record)
#endif
            return
        }
#if targetEnvironment(macCatalyst)
        let records: [FileUndoRecord]
        switch lastOp {
        case .copy(let values), .move(let values), .delete(let values): records = values
        case .zip(let record), .rename(let record): records = [record]
        case .cloud: records = []
        }
        let deletionGroups = Set(records.compactMap(\.deletionBatchID))
        guard !transferJobs.contains(where: { job in
            guard let group = job.deletionBatchID, deletionGroups.contains(group) else { return false }
            return job.state != .cancelled && (job.state != .completed || job.historyCommitted != true)
        }) else { updateGlobalStatus(L10n.get("transfer_paths_busy")); return }
        guard allowTransferPaths(writing: records.flatMap { [$0.source, $0.destination] + [$0.replacedBackup, $0.quarantinedSource].compactMap { $0 } }) else { return }
        let predecessors = operationHistory[..<index].reversed().flatMap { operation -> [FileUndoRecord] in
            switch operation {
            case .copy(let files), .move(let files): return Array(files.reversed())
            default: return []
            }
        }
#endif
        showProgress(String(format: L10n.get("undo_progress"), operationLabel(lastOp)), progress: 0, cancellable: true, indeterminate: true)
        DispatchQueue.global(qos: .userInitiated).async {
            let persistReplacementUndo: (() throws -> Void)?
#if targetEnvironment(macCatalyst)
            persistReplacementUndo = {
                try DispatchQueue.main.sync {
                    self.persistOperationHistory()
                    try self.requireDurableOperationHistory()
                }
            }
#else
            persistReplacementUndo = nil
#endif
            do {
                switch lastOp {
                case .delete(let files):
                    for file in files.reversed() { try file.undo(move: true, checkCancellation: self.operationCancellation.check) }
                case .move(let files):
                    for file in files.reversed() {
                        try file.undo(move: true, checkCancellation: self.operationCancellation.check,
                            didRestore: {
                                try self.finishRenameReceipt(file)
#if targetEnvironment(macCatalyst)
                                if let previous = predecessors.first(where: { !$0.completed && $0.destination.path == file.source.path }),
                                   let persistReplacementUndo {
                                    try previous.recordNTFSRestoration(from: file, persist: persistReplacementUndo)
                                }
#endif
                            },
                            persistReplacementUndo: persistReplacementUndo)
                    }
                case .copy(let files):
                    for file in files.reversed() {
                        try file.undo(move: false, checkCancellation: self.operationCancellation.check,
                                      persistReplacementUndo: persistReplacementUndo)
                    }
                case .zip(let record): try record.undo(move: false, checkCancellation: self.operationCancellation.check)
                case .rename(let record): try record.undo(move: true, checkCancellation: self.operationCancellation.check)
                case .cloud: break
                }
                
                DispatchQueue.main.async {
                    self.operationHistory.remove(at: index)
                    self.refreshAllPanes(clearSelectionIn: [])
                    self.finishProgress(String(format: L10n.get("undo_done"), 1))
                }
            } catch {
                DispatchQueue.main.async {
                    switch lastOp {
                    case .delete(let files):
                        files.filter { !$0.completed }.forEach { $0.setHistoryError(error) }
                        self.operationHistory[index] = .delete(files: files.filter { !$0.completed })
                    case .move(let files):
                        files.filter { !$0.completed }.forEach { $0.setHistoryError(error) }
                        self.operationHistory[index] = .move(files: files.filter { !$0.completed })
                    case .copy(let files):
                        files.filter { !$0.completed }.forEach { $0.setHistoryError(error) }
                        self.operationHistory[index] = .copy(files: files.filter { !$0.completed })
                    case .zip(let record), .rename(let record): record.setHistoryError(error); self.persistOperationHistory()
                    case .cloud: break
                    }
                    self.refreshAllPanes(clearSelectionIn: [])
                    self.finishProgress(String(format: L10n.get("undo_failed"), HistoryFailure(error).undoMessage))
                }
            }
        }
    }
}
