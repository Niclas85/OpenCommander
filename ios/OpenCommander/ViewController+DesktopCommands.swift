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

extension ViewController: UIDocumentPickerDelegate {
    func presentFolderPicker() {
        folderPickerPane = activePane ?? leftPane
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
#if !targetEnvironment(macCatalyst)
        if controller === singleFilePicker {
            singleFilePicker = nil
            if let url = urls.first { openPickedMobileFile(url, from: controller) }
            return
        }
#endif
        defer { folderPickerPane = nil; folderPickerAppliesToBothPanes = false }
        guard let url = urls.first, let pane = folderPickerPane ?? activePane else { return }
#if targetEnvironment(macCatalyst)
        let startedSecurityScope = url.startAccessingSecurityScopedResource()
        do {
            guard HostFileSystem.isDirectory(url) else { throw CocoaError(.fileReadNoSuchFile) }
            _ = try HostFileSystem.directoryContents(at: url, showHidden: false)
        } catch {
            if startedSecurityScope { url.stopAccessingSecurityScopedResource() }
            showFolderAccessFailure(error)
            return
        }
        if startedSecurityScope { securityScopedURLs.append(url) }
#else
        retainMobileFolderAccess(url)
#endif
        if folderPickerAppliesToBothPanes {
            UserDefaults.commander.set(true, forKey: "ios_main_folder_onboarding_v3_completed")
            for targetPane in [leftPane, rightPane].compactMap({ $0 }) {
                saveFolderBookmark(url, forPane: targetPane.title)
                openLocation(url, in: targetPane, persistPath: false)
            }
        } else {
            saveFolderBookmark(url, forPane: pane.title)
            openLocation(url, in: pane, persistPath: false)
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
#if !targetEnvironment(macCatalyst)
        if controller === singleFilePicker {
            singleFilePicker = nil
            return
        }
#endif
        folderPickerPane = nil
        folderPickerAppliesToBothPanes = false
    }

    func openLocation(_ url: URL, in pane: CommanderPane, persistPath: Bool = true,
                      openContainingFolderIfNeeded: Bool = false) {
#if targetEnvironment(macCatalyst)
        prepareOpeningLocation(in: pane, persistPath: persistPath, openContainingFolderIfNeeded: openContainingFolderIfNeeded) { url }
#else
        finishOpeningLocation(url, in: pane, persistPath: persistPath)
#endif
    }

#if targetEnvironment(macCatalyst)
    private func prepareOpeningLocation(in pane: CommanderPane, persistPath: Bool = true,
                                        openContainingFolderIfNeeded: Bool = false,
                                        requestedURL: @escaping () -> URL?) {
        guard canNavigate(pane) else { return }
        let revision = pane.navigationRevision
        activePane = pane
        updateGlobalStatus(L10n.get("directory_loading"))
        locationPreparation.prepare(slot: pane.title, read: { () -> (valid: Bool, folder: (URL, DesktopLocationOpenMetadata)?) in
            guard let url = requestedURL() else { return (false, nil) }
            return (true, DesktopLocationOpenMetadata.navigationFolder(url, openContainingFolderIfNeeded: openContainingFolderIfNeeded))
        }, isCurrent: { [weak self, weak pane] in
            guard let self, let pane else { return false }
            return pane.navigationRevision == revision && self.canNavigate(pane)
        }, onTimeout: { [weak self, weak pane] in
            guard let self, let pane, self.activePane === pane else { return }
            self.updateGlobalStatus(L10n.get("file_open_slow"))
        }, completion: { [weak self, weak pane] result in
            guard let self, let pane else { return }
            guard let (folder, metadata) = result.folder else {
                if self.activePane === pane { self.updateGlobalStatus(L10n.get(result.valid ? "path_not_found" : "path_invalid")) }
                return
            }
            self.finishOpeningLocation(folder, in: pane, persistPath: persistPath,
                                       preparedTreePath: metadata.treePath, status: metadata.status)
        })
    }

    func restoreDesktopStartup(pane: CommanderPane, requested: String?, fallback: URL, argumentFailure: String?) {
        let defaults = UserDefaults.commander
        let title = pane.title
        let visited = defaults.string(forKey: "folder_last_visited_pane_\(title)")
        let stored = defaults.string(forKey: pathKey(forPane: title))
        let bookmark = defaults.data(forKey: bookmarkKey(forPane: title))
        let revision = pane.navigationRevision
        if activePane === pane, requested != nil || visited != nil || stored != nil || bookmark != nil {
            updateGlobalStatus(L10n.get("directory_loading"))
        }
        locationPreparation.prepare(slot: title, read: { () -> (folder: DesktopPreparedFolder?, explicit: Bool, failure: String?) in
            var failure = argumentFailure
            if let requested {
                if let url = CommanderTools.searchDirectory(requested) {
                    if let folder = DesktopPreparedFolder.requested(url, isOpenable: Self.isOpenableDirectory) {
                        return (folder, true, nil)
                    }
                    failure = "path_not_found"
                } else {
                    failure = "path_invalid"
                }
            }
            return (DesktopPreparedFolder.saved(visitedPath: visited, storedPath: stored, bookmark: bookmark), false, failure)
        }, isCurrent: { [weak self, weak pane] in
            guard let self, let pane else { return false }
            return pane.navigationRevision == revision && self.canNavigate(pane)
        }, completion: { [weak self, weak pane] result in
            guard let self, let pane else { return }
            if let scope = result.folder?.takeScope() { self.securityScopedURLs.append(scope) }
            if result.explicit, let folder = result.folder {
                self.finishOpeningLocation(folder.url, in: pane, persistPath: true, recordHistory: false,
                                           preparedTreePath: folder.treePath)
                return
            }
            if let renewed = result.folder?.renewedBookmark,
               defaults.data(forKey: self.bookmarkKey(forPane: title)) == bookmark {
                defaults.set(renewed.path, forKey: self.pathKey(forPane: title))
                defaults.set(renewed.data, forKey: self.bookmarkKey(forPane: title))
            }
            let folder = result.folder
            pane.setRoot(FileEntry(url: folder?.url ?? fallback, parent: nil, knownDirectory: true),
                         recordHistory: false, preparedTreePath: folder?.treePath)
            self.startupPlaceholderRevisions[title] = folder == nil ? pane.navigationRevision : nil
            pane.rebuildTree()
            pane.refreshFiles()
            self.restoreDesktopOnlineSession(in: pane)
            if self.activePane === pane, pane.onlineNavigation == nil, !self.operationInProgress {
                let missingSavedPath = folder == nil && (visited != nil || stored != nil || bookmark != nil)
                self.updateGlobalStatus(L10n.get(result.failure ?? (missingSavedPath ? "path_not_found" : "ready")))
            }
            self.updateDesktopActions()
        })
    }

    func restoreDesktopOnlineSession(in pane: CommanderPane) {
        guard presentedViewController == nil, let saved = OnlinePaneSession.load(pane.title) else { return }
        let previouslyActive = activePane
        activePane = pane
        defer { activePane = previouslyActive }
        if saved.location == "onedrive-online" {
            openOnlineBrowser(remote: nil, restored: saved)
        } else if let cloud = CloudConnection.load().first(where: { $0.locationPath == saved.location }) {
            openOnlineBrowser(remote: nil, cloud: cloud, restored: saved)
        } else if let remote = RemoteConnection.load().first(where: { $0.locationPath == saved.location }) {
            openOnlineBrowser(remote: remote, restored: saved)
        }
    }

    func openTypedDesktopLocation(_ input: String, in pane: CommanderPane) {
        guard canNavigate(pane) else { return }
        let revision = pane.navigationRevision
        updateGlobalStatus(L10n.get("directory_loading"))
        locationPreparation.prepare(slot: pane.title, read: { () -> (URL, DesktopTypedPathTarget)? in
            // Foundation URL standardization itself can stat a network path.
            guard let requested = CommanderTools.searchDirectory(input) else { return nil }
            let url = NativeDirectoryContents.browserPath(requested)
            return (url, DesktopTypedPathTarget.read(url, supportsArchive: CommanderNativeArchive.supports))
        }, isCurrent: { [weak self, weak pane] in
            guard let self, let pane else { return false }
            return pane.navigationRevision == revision && self.canNavigate(pane)
        }, onTimeout: { [weak self, weak pane] in
            guard let self, let pane, self.activePane === pane else { return }
            self.updateGlobalStatus(L10n.get("file_open_slow"))
        }, completion: { [weak self, weak pane] result in
            guard let self, let pane else { return }
            guard let (url, target) = result else {
                if self.activePane === pane { self.updateGlobalStatus(L10n.get("path_invalid")) }
                return
            }
            let treePath: String?
            switch target {
            case .directory(let resolved): treePath = resolved
            case .archive: treePath = nil
            case .missing, .notFolder:
                if self.activePane === pane {
                    self.updateGlobalStatus(L10n.get(target == .missing ? "path_not_found" : "path_not_folder"))
                }
                return
            }
            let path = URL.nativeFileURL(url.path, isDirectory: treePath != nil)
            pane.setRoot(FileEntry(url: path, parent: nil, knownDirectory: treePath != nil), preparedTreePath: treePath)
            pane.rebuildTree()
            pane.refreshFiles()
            if self.activePane === pane { self.updateGlobalStatus(L10n.get("folder_opened")) }
        })
    }
#endif

    func finishOpeningLocation(_ url: URL, in pane: CommanderPane, persistPath: Bool, recordHistory: Bool = true,
                                       preparedTreePath: String? = nil, status: String? = nil) {
        UserDefaults.commander.removeObject(forKey: OnlinePaneSession.key(pane.title))
        if persistPath {
            UserDefaults.commander.set(url.path, forKey: pathKey(forPane: pane.title))
            UserDefaults.commander.removeObject(forKey: bookmarkKey(forPane: pane.title))
        }
        pane.setRoot(FileEntry(url: url, parent: nil, knownDirectory: preparedTreePath == nil ? nil : true),
                     recordHistory: recordHistory, preparedTreePath: preparedTreePath)
        pane.rebuildTree()
        pane.refreshFiles()
#if targetEnvironment(macCatalyst)
        if activePane === pane {
            updateGlobalStatus(status ?? L10n.get("folder_opened"))
            updateDesktopWindowTitle()
        }
#else
        activePane = pane
        updateGlobalStatus(L10n.get("storage_tree_ready"))
#endif
    }

    func pathKey(forPane title: String) -> String {
        "folder_path_pane_\(title)"
    }

#if targetEnvironment(macCatalyst)
    // Navigation must survive a restart too, not only choosing a location.
    // Keep this separate from the access bookmark: a child folder must never
    // replace or discard the user's existing security-scoped root grant.
    func recordVisitedLocalDirectory(_ url: URL, forPane title: String) {
        guard url.isFileURL else { return }
        let pane = title == "1" ? leftPane : rightPane
        guard let pane, pane.onlineNavigation == nil, !pane.isBrowsingOnlineArchive,
              startupPlaceholderRevisions[title] != pane.navigationRevision else { return }
        startupPlaceholderRevisions.removeValue(forKey: title)
        UserDefaults.commander.set(url.path, forKey: "folder_last_visited_pane_\(title)")
        if activePane === pane { updateDesktopWindowTitle() }
    }

    func updateDesktopWindowTitle() {
        let profileName = CommanderProfile.alternate?.directory.lastPathComponent
        let location: String?
        if let pane = activePane {
            if let online = pane.onlineNavigation?.title, !online.isEmpty {
                location = online
            } else if let current = pane.currentDirectory {
                location = current.name().isEmpty ? current.displayPath() : current.name()
            } else {
                location = nil
            }
        } else {
            location = nil
        }
        let formatted = CommanderPlatform.current.formatWindowTitle(profileName: profileName, location: location)
        CommanderPlatform.current.applyWindowTitle(formatted, in: view)
    }

    @objc func openNewPaneTab() {
        guard !operationInProgress else { return }
        (activePane ?? leftPane)?.openNewTab()
    }

    @objc func closeActivePaneTab() {
        guard !operationInProgress else { return }
        activePane?.closeActiveTab()
    }

    @objc func selectNextPaneTab() {
        guard !operationInProgress else { return }
        activePane?.selectNextTab()
    }

    @objc func selectPreviousPaneTab() {
        guard !operationInProgress else { return }
        activePane?.selectPreviousTab()
    }
#endif

    func bookmarkKey(forPane title: String) -> String {
        "folder_bookmark_pane_\(title)"
    }

    func saveFolderBookmark(_ url: URL, forPane title: String) {
#if targetEnvironment(macCatalyst)
        CommanderPlatform.current.saveFolderBookmark(url, forPane: title, defaults: .commander)
#else
        do {
            let data = try url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.commander.set(data, forKey: bookmarkKey(forPane: title))
            let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
            if canonical != mobileDocumentsURL.standardizedFileURL.resolvingSymlinksInPath() {
                var folders = UserDefaults.commander.dictionary(forKey: "media_connected_folders") as? [String: Data] ?? [:]
                folders[canonical.path] = data
                UserDefaults.commander.set(folders, forKey: "media_connected_folders")
            }
        } catch {
            updateGlobalStatus(String(format: L10n.get("error_prefix"), error.localizedDescription))
        }
#endif
    }

#if !targetEnvironment(macCatalyst)
    func restoreFolderLocation(forPane title: String) -> URL? {
        guard let data = UserDefaults.commander.data(forKey: bookmarkKey(forPane: title)) else { return nil }
        do {
            var stale = false
            let url = try URL(resolvingBookmarkData: data, options: .withoutImplicitStartAccessing,
                              relativeTo: nil, bookmarkDataIsStale: &stale)
            retainMobileFolderAccess(url)
            if stale { saveFolderBookmark(url, forPane: title) }
            return url
        } catch {
            // A temporarily offline provider must not erase a persisted grant.
            failedRestoredPaneTitles.insert(title)
            return nil
        }
    }
#endif

    func clearStoredFolderLocation(forPane title: String) {
        UserDefaults.commander.removeObject(forKey: bookmarkKey(forPane: title))
        UserDefaults.commander.removeObject(forKey: pathKey(forPane: title))
    }

    func showRestoredFolderAccessRecovery() {
        let failedTitles = failedRestoredPaneTitles
        failedRestoredPaneTitles.removeAll()
        if failedTitles.count == 1, let title = failedTitles.first {
            activePane = title == rightPane.title ? rightPane : leftPane
        }
        let alert = UIAlertController(
            title: L10n.get("storage_tree_failed"),
            message: L10n.get("help_access_ios"),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: L10n.get("choose_another_folder"), style: .default) { _ in
            self.folderPickerAppliesToBothPanes = failedTitles.count > 1
            self.presentFolderPicker()
        })
        alert.addAction(UIAlertAction(title: L10n.get("later"), style: .cancel))
        DispatchQueue.main.async { self.present(alert, animated: true) }
    }

    func showFolderAccessFailure(_ error: Error) {
        updateGlobalStatus(L10n.get("storage_tree_failed"))
        let alert = UIAlertController(
            title: L10n.get("storage_tree_failed"),
            message: L10n.get(MobileStorageIssue.key(for: error)),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: L10n.get("choose_another_folder"), style: .default) { _ in
            self.presentFolderPicker()
        })
        alert.addAction(UIAlertAction(title: L10n.get("later"), style: .cancel))
        present(alert, animated: true)
    }

#if !targetEnvironment(macCatalyst)
    func volumeStatus(for url: URL) -> String {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeLocalizedFormatDescriptionKey, .volumeIsReadOnlyKey]
        let values = try? url.resourceValues(forKeys: keys)
        let name = values?.volumeName ?? url.lastPathComponent
        let writable = HostFileSystem.hasWritableVolumeAccess(url, values: values)
        return HostFileSystem.volumeStatus(name: name, format: values?.volumeLocalizedFormatDescription, writable: writable)
    }
#endif

    @objc func copySelectionToClipboard() {
        placeSelectionOnClipboard(move: false)
    }

    @objc func cutSelectionToClipboard() {
        placeSelectionOnClipboard(move: true)
    }

    var filePasteboard: UIPasteboard? {
#if DEBUG && targetEnvironment(macCatalyst)
        if CommanderRuntimeHooks.isMacUITestHost,
           ProcessInfo.processInfo.arguments.contains("--mac-parity-isolated-clipboard") {
            guard let root = AppDelegate.macUITestRoot,
                  (try? String(contentsOf: root.appendingPathComponent("Owned.scope"), encoding: .utf8)) == "Own copy admission fixture" else { return nil }
            return UIPasteboard(name: UIPasteboard.Name("OpenCommander." + root.lastPathComponent), create: true)
        }
#endif
        return .general
    }

    func placeSelectionOnClipboard(move: Bool) {
#if targetEnvironment(macCatalyst)
        if let browser = activePane?.onlineBrowser { fileClipboard = nil; browser.copyOnlineSelection(move: move); return }
        OneDriveBrowser.clipboard = nil
#endif
        guard let pane = activePane else { return }
        let urls = pane.selectedEntries().filter { $0.isPhysical() }.map(\.url)
        guard !urls.isEmpty else {
            updateGlobalStatus(L10n.get("no_file_selected"))
            return
        }
        guard let pasteboard = filePasteboard else { return }
        pasteboard.setObjects(urls.map { $0 as NSURL }, localOnly: false, expirationDate: nil)
        fileClipboard = FileClipboard(urls: urls, move: move, changeCount: pasteboard.changeCount)
        updateGlobalStatus(String(format: L10n.get(move ? "clipboard_cut" : "clipboard_copied"), urls.count))
    }

#if targetEnvironment(macCatalyst)
    func exportOnlineSelection(_ selection: OneDriveSelection, to target: FileEntry, move: Bool,
                               dropDestination: FileDropDestination? = nil) {
        guard !selection.items.isEmpty, !fileOperationInProgress, !externalDropInProgress,
              !operationInProgress, presentedViewController == nil else { return }
        guard target.isPhysical() else { updateGlobalStatus(L10n.get("target_not_writable")); return }
        let directory = target.url
        let pendingPaths = selection.items.map { directory.appendingPathComponent($0.name) }
        fileOperationInProgress = true
        updateGlobalStatus(L10n.get("transfer_preparing_paths"))
        let finish: () -> Void = { [weak self] in self?.fileOperationInProgress = false }
#if DEBUG
        let fixture = CommanderRuntimeHooks.isMacUITestHost &&
            ProcessInfo.processInfo.arguments.contains("--mac-parity-cloud-download-admission") ? AppDelegate.macUITestRoot : nil
#endif
        prepareFileAccess(cancelled: finish, read: { cancellation in
            guard let binding = dropDestination ?? FileDropDestination(directory) else {
                throw FileDropTransfer.error(L10n.get("target_not_writable"))
            }
#if DEBUG
            if let fixture, directory.path == fixture.appendingPathComponent("Right").path {
                try Self.holdFilePreparation(in: fixture, hold: "HoldCloudTarget.txt", ready: "CloudTargetReady.txt")
            }
#endif
            try cancellation.check()
            guard binding.isCurrent else { throw CommanderArchiveFailure.destinationChanged }
            guard FileEntry.allowsWriting(to: directory) else {
                let key = CommanderFileProperties.isReadOnlyFileSystem(at: directory) ? "mobile_error_readonly" : "target_not_writable"
                throw FileDropTransfer.error(L10n.get(key))
            }
            let paths = CommanderLocalReservation(writing: pendingPaths)
            let reservation = CommanderLocalReservation(writing: [directory])
            guard binding.isCurrent else { throw CommanderArchiveFailure.destinationChanged }
            return (binding, paths, reservation)
        }) { [weak self] result in
            finish()
            guard let self else { return }
            switch result {
            case .success(let (binding, paths, reservation)):
                guard self.presentedViewController == nil else { return }
                selection.browser.exportOnline(selection, to: directory, move: move, binding: binding, paths: paths, reservation: reservation)
            case .failure(let error):
                self.updateGlobalStatus(error.localizedDescription)
            }
        }
    }
#endif

    @objc func pasteClipboard() {
        guard !operationInProgress else { return }
        // A cut intent belongs to the exact clipboard revision created by this
        // app. Copying in Finder (or any other app) must never reuse old paths
        // or accidentally turn an external copy into a move.
        guard let pasteboard = filePasteboard else { return }
        let revision = pasteboard.changeCount
        if let stored = fileClipboard, stored.changeCount != revision {
            fileClipboard = nil
        }
        let internalClipboard = fileClipboard
#if targetEnvironment(macCatalyst)
        if let remote = OneDriveBrowser.currentClipboard(in: pasteboard) {
            if let browser = activePane?.onlineBrowser { browser.receiveOnline(remote.selection, move: remote.move) }
            else if let target = activePane?.currentDirectory { exportOnlineSelection(remote.selection, to: target, move: remote.move) }
            return
        }
        if let browser = activePane?.onlineBrowser {
            let urls = pasteboard.urls ?? internalClipboard?.urls ?? []
            guard pasteboard.changeCount == revision else {
                updateGlobalStatus(L10n.get("clipboard_source_unavailable"))
                return
            }
            let move = internalClipboard?.move == true && internalClipboard?.urls == urls
            browser.receiveLocal(urls, move: move, completion: { [weak self] in
                if self?.fileClipboard?.changeCount == revision { self?.fileClipboard = nil }
            })
            return
        }
#endif
        guard let pane = activePane, let target = pane.currentDirectory else { return }
#if !targetEnvironment(macCatalyst)
        guard target.canWriteDirectory() else {
            updateGlobalStatus(target.directoryWriteDenialMessage)
            return
        }
#endif
        let urls = internalClipboard?.urls ?? pasteboard.urls ?? []
        guard pasteboard.changeCount == revision else {
            updateGlobalStatus(L10n.get("clipboard_source_unavailable"))
            return
        }
        guard !urls.isEmpty else {
            updateGlobalStatus(L10n.get("clipboard_empty"))
            return
        }
#if !targetEnvironment(macCatalyst)
        guard SafeFileOperations.clipboardSourcesAvailable(urls) else {
            updateGlobalStatus(L10n.get("clipboard_source_unavailable"))
            return
        }
#endif
        executeClipboardPaste(urls: urls, move: internalClipboard?.move == true, target: target, targetPane: pane)
    }

    func executeClipboardPaste(urls: [URL], move: Bool, target: FileEntry, targetPane: CommanderPane) {
#if targetEnvironment(macCatalyst)
        let revision = fileClipboard?.changeCount
        runFileOperation(sources: urls.map { FileEntry(url: $0, parent: nil) }, sourcePane: nil,
            targetDirectory: target, move: move, clipboardPaste: true) { [weak self] in
                guard move, let revision, self?.fileClipboard?.changeCount == revision else { return }
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    guard urls.allSatisfy({ !SafeFileOperations.exists($0) }) else { return }
                    DispatchQueue.main.async { [weak self] in
                        if self?.fileClipboard?.changeCount == revision { self?.fileClipboard = nil }
                    }
                }
            }
#else
        let targetURL = target.url
        showProgress(String(format: L10n.get(move ? "moving_items" : "copying_items"), urls.count), progress: 0, cancellable: true)
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            var moved: [FileUndoRecord] = []
            var copied: [FileUndoRecord] = []
            var failure: Error?

            for (index, source) in urls.enumerated() {
                let sourcePath = source.resolvingSymlinksInPath().path
                let targetPath = targetURL.resolvingSymlinksInPath().path
                var sourceIsDirectory: ObjCBool = false
                fm.fileExists(atPath: source.path, isDirectory: &sourceIsDirectory)
                if sourceIsDirectory.boolValue && (targetPath == sourcePath || targetPath.hasPrefix(sourcePath + "/")) {
                    failure = NSError(domain: "OpenCommander", code: 10, userInfo: [NSLocalizedDescriptionKey: String(format: L10n.get("cannot_copy_into_self"), source.lastPathComponent)])
                    break
                }
                let preferred = targetURL.appendingPathComponent(source.lastPathComponent)
                if preferred.standardizedFileURL == source.standardizedFileURL { continue }
                let destination = self.uniqueURL(in: targetURL, name: source.lastPathComponent)
                let accessed = source.startAccessingSecurityScopedResource()
                defer { if accessed { source.stopAccessingSecurityScopedResource() } }
                do {
                    try self.operationCancellation.check()
                    if move {
                        try fm.moveItem(at: source, to: destination)
                        moved.append(FileUndoRecord(source: source, destination: destination, replacedBackup: nil))
                    } else {
                        _ = try SafeFileOperations.copyReplacing(source: source, destination: destination, replace: false,
                                                               copy: self.operationCancellation.copy)
                        copied.append(FileUndoRecord(source: source, destination: destination, replacedBackup: nil))
                    }
                } catch {
                    failure = error
                    break
                }
                let progress = Int((Double(index + 1) / Double(max(1, urls.count))) * 100)
                DispatchQueue.main.async { self.updateProgress(progress: progress) }
            }

            DispatchQueue.main.async {
                if !moved.isEmpty { self.operationHistory.append(.move(files: moved)) }
                if !copied.isEmpty { self.operationHistory.append(.copy(files: copied)) }
                if move && failure == nil { self.fileClipboard = nil }
                self.refreshAllPanes(clearSelectionIn: [targetPane])
                if let failure {
                    self.finishProgress(String(format: L10n.get("error_prefix"), failure.localizedDescription))
                } else {
                    let count = move ? moved.count : copied.count
                    self.finishProgress(String(format: L10n.get(move ? "moved_items" : "copied_items"), count))
                }
            }
        }
#endif
    }

    @objc func selectAllInActivePane() {
#if targetEnvironment(macCatalyst)
        if let browser = activePane?.onlineBrowser { browser.selectAllOnline(); return }
#endif
        guard let pane = activePane else { return }
        pane.selectedKeys = Set(pane.visibleEntries.filter { !$0.isUpButton }.map { $0.key() })
        pane.updateSelectionStatus()
        pane.fileList.reloadData()
    }

    @objc func refreshDisplayedPanes() {
#if targetEnvironment(macCatalyst)
        let selectedPane = activePane
        for pane in [leftPane, rightPane].compactMap({ $0 }) {
            if let browser = pane.onlineBrowser {
                browser.refreshOnline()
            } else {
                pane.reloadTreeKeepingExpansion()
                pane.refreshFiles()
                if pane === selectedPane { restoreLocalLocationStatus(for: pane) }
            }
        }
#else
        guard let pane = activePane else { return }
        pane.reloadTreeKeepingExpansion()
        pane.refreshFiles()
        updateGlobalStatus(volumeStatus(for: pane.currentDirectory.url))
#endif
    }

    @objc func toggleHiddenFiles() {
        let visible = !UserDefaults.commander.bool(forKey: "show_hidden_files")
        UserDefaults.commander.set(visible, forKey: "show_hidden_files")
#if targetEnvironment(macCatalyst)
        leftPane.onlineBrowser?.refreshVisibility()
        rightPane.onlineBrowser?.refreshVisibility()
#endif
        leftPane.reloadTreeKeepingExpansion()
        rightPane.reloadTreeKeepingExpansion()
        leftPane.refreshFiles()
        rightPane.refreshFiles()
        updateDesktopActions()
        updateGlobalStatus(L10n.get(visible ? "hidden_visible" : "hidden_hidden"))
    }

    @objc func openSelectedEntry() {
#if targetEnvironment(macCatalyst)
        if let browser = activePane?.onlineBrowser { browser.openOnlineSelection(); return }
#endif
        guard let pane = activePane, let entry = pane.selectedEntries().first else {
            updateGlobalStatus(L10n.get("no_file_selected"))
            return
        }
        if entry.opensInPaneByDefault() {
            pane.openDirectory(entry)
        } else {
#if targetEnvironment(macCatalyst)
            openDesktopEntry(entry)
#else
            openExternal(entry)
#endif
        }
    }

#if targetEnvironment(macCatalyst)
    func openDesktopEntry(_ entry: FileEntry) {
        let mime = entry.mimeType()
        if ["image/", "video/", "audio/"].contains(where: { mime.hasPrefix($0) }) {
            previewFile(entry)
        } else {
            openExternal(entry)
        }
    }
#endif

    @objc func previewSelectedEntry() {
#if targetEnvironment(macCatalyst)
        if let browser = activePane?.onlineBrowser { browser.previewOnlineSelection(); return }
#endif
        guard let entry = activePane?.selectedEntries().first else {
            updateGlobalStatus(L10n.get("no_file_selected"))
            return
        }
        if entry.opensInPaneByDefault() {
            showFileInfo()
        } else {
#if targetEnvironment(macCatalyst)
            previewFile(entry)
#else
            openExternal(entry)
#endif
        }
    }

    @objc func duplicateSelection() {
        guard !operationInProgress else { return }
#if targetEnvironment(macCatalyst)
        if let browser = activePane?.onlineBrowser { browser.duplicateOnlineSelection(); return }
#endif
        guard !operationInProgress, let pane = activePane else { return }
        let sources = pane.selectedEntries().filter { $0.isPhysical() }
        guard !sources.isEmpty else {
            updateGlobalStatus(L10n.get("no_file_selected"))
            return
        }
        guard pane.currentDirectory.canWriteDirectory() else {
            updateGlobalStatus(pane.currentDirectory.directoryWriteDenialMessage)
            return
        }
#if targetEnvironment(macCatalyst)
        guard allowTransferPaths(reading: sources.map(\.url), writing: [pane.currentDirectory.url]) else { return }
#endif
        showProgress(String(format: L10n.get("duplicating_items"), sources.count), progress: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            var copied: [FileUndoRecord] = []
            var failure: Error?
            for (index, source) in sources.enumerated() {
                let destination = self.uniqueURL(in: pane.currentDirectory.url, name: source.name())
                do {
                    try fm.copyItem(at: source.url, to: destination)
                    copied.append(FileUndoRecord(source: source.url, destination: destination, replacedBackup: nil))
                } catch {
                    failure = error
                    break
                }
                let progress = Int((Double(index + 1) / Double(sources.count)) * 100)
                DispatchQueue.main.async { self.updateProgress(progress: progress) }
            }
            DispatchQueue.main.async {
                if !copied.isEmpty { self.operationHistory.append(.copy(files: copied)) }
                self.refreshAllPanes(clearSelectionIn: [pane])
                if let failure {
                    self.finishProgress(String(format: L10n.get("error_prefix"), failure.localizedDescription))
                } else {
                    self.finishProgress(String(format: L10n.get("duplicated_items"), copied.count))
                }
            }
        }
    }

    @objc func showFileInfo() {
#if targetEnvironment(macCatalyst)
        if let browser = activePane?.onlineBrowser { browser.infoOnlineSelection(); return }
#endif
        guard !operationInProgress, let entry = activePane?.selectedEntries().first else {
            updateGlobalStatus(L10n.get("no_file_selected"))
            return
        }
        loadFileInfo(entry)
    }

    @discardableResult
    func loadFileInfo(_ entry: FileEntry, folder: CommanderFileProperties? = nil,
                              update: ((String?) -> Void)? = nil) -> () -> Void {
        if update == nil { updateGlobalStatus(L10n.get("file_info_loading")) }
        let request = UUID()
        let progress = Progress.discreteProgress(totalUnitCount: 1)
        fileInfoRequest = request
        DispatchQueue.global(qos: .utility).async {
            guard !progress.isCancelled else { return }
            let physical = entry.isPhysical()
            let useSystemFileType = L10n.resolvedLanguage(Bundle.main.preferredLocalizations.first ?? "en")
                == L10n.resolvedLanguage(L10n.currentLanguage)
            let properties = folder ?? (physical
                ? CommanderFileProperties(at: entry.url, includeLocalizedType: useSystemFileType) : nil)
            let archiveProperties = !physical ? try? entry.archiveProperties() : nil
            let directory = physical ? properties?.isDirectory == true : entry.zipDirectory
            let folderSize = folder?.folderSizeDescription(cancellation: progress)
            guard !progress.isCancelled else { return }
            let bytes = directory ? nil : (physical ? properties?.size : archiveProperties?.size)
            let size = folderSize ?? bytes.map(CommanderFileProperties.byteDescription)
                ?? L10n.get(directory ? "properties_folder_uncalculated" : "properties_unknown")
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: L10n.currentLanguage)
            formatter.dateStyle = .medium; formatter.timeStyle = .medium
            let created = properties?.created.map(formatter.string) ?? L10n.get("properties_unknown")
            let modified = physical ? properties?.modified.map(formatter.string) ?? L10n.get("properties_unknown") :
                archiveProperties?.modifiedDescription ?? L10n.get("properties_unknown")
            let permissions = properties?.permissions ?? L10n.get("properties_unknown")
            let kind: String
            if properties?.isSymbolicLink == true { kind = L10n.get("properties_link") }
            else if directory { kind = L10n.get("folder") }
            else if let description = properties?.localizedTypeDescription { kind = description }
            else {
                // System type names follow the bundle/system language, not our
                // language dropdown. An extension plus translated "File" is
                // accurate without mixing an English sentence into German UI.
                let ext = (entry.name() as NSString).pathExtension.uppercased()
                kind = ext.isEmpty ? L10n.get("file") : ext + " — " + L10n.get("file")
            }
            var message = String(format: L10n.get("file_info_message"), entry.name(), kind,
                entry.displayPath(), size, created, modified, physical ? permissions : L10n.get("volume_read_only"))
            if let properties { message += "\n\n" + properties.extraDescription }
            if let archiveProperties { message += "\n\n" + archiveProperties.extraDescription }
            else if !physical { message += "\n\n" + L10n.get("properties_archive_unavailable") }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.fileInfoRequest == request else { return }
                self.fileInfoRequest = nil
                if let update {
                    update(message)
                    return
                }
                guard self.presentedViewController == nil else { return }
                self.showScrollableDialog(title: L10n.get("file_info"), message: message,
                    actionTitle: properties?.canCalculateFolderSize == true ? L10n.get("calculate_folder_size") : nil,
                    update: { [weak self] completion in
                        guard let properties, properties.canCalculateFolderSize else { return nil }
                        return self?.loadFileInfo(entry, folder: properties, update: completion)
                    })
                self.updateGlobalStatus(L10n.get("file_info"))
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.fileInfoRequest == request else { return }
            progress.cancel()
            self.fileInfoRequest = nil
            if let update { update(nil) }
            else { self.updateGlobalStatus(L10n.get("file_info_timeout")) }
        }
        return { [weak self] in
            progress.cancel()
            guard self?.fileInfoRequest == request else { return }
            self?.fileInfoRequest = nil
        }
    }

    @objc func moveSelectionToTrash() {
#if targetEnvironment(macCatalyst)
        if let browser = activePane?.onlineBrowser { browser.deleteOnlineSelection(); return }
#endif
        let panes = selectedPanes()
        let sources = selectedEntriesFromPanes(panes)
        guard !sources.isEmpty else {
            updateGlobalStatus(L10n.get("no_file_selected"))
            return
        }
        guard sources.allSatisfy({ $0.isPhysical() }) else {
            updateGlobalStatus(L10n.get("zip_read_only"))
            return
        }
#if targetEnvironment(macCatalyst)
        if sources.contains(where: { HostFileSystem.usesPrivateWebDAVTrash($0.url) }) {
            confirmDeleteSelection()
            return
        }
#endif
        executeDeleteOperation(panes: panes, sources: sources, toTrash: true)
    }

    @objc func showGoToFolderDialog() {
        let alert = UIAlertController(title: L10n.get("go_to_folder"), message: L10n.get("go_to_folder_prompt"), preferredStyle: .alert)
        alert.addTextField { field in
            field.accessibilityIdentifier = "GoToFolderPath"
            field.text = self.activePane?.currentDirectory.url.path
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
        }
        alert.addAction(UIAlertAction(title: L10n.get("open"), style: .default) { [weak alert] _ in
            guard let value = alert?.textFields?.first?.text,
                  let pane = self.activePane else { return }
#if targetEnvironment(macCatalyst)
            self.prepareOpeningLocation(in: pane) { CommanderTools.searchDirectory(value) }
#else
            guard let url = CommanderTools.searchDirectory(value) else {
                self.updateGlobalStatus(L10n.get("path_invalid")); return
            }
            self.openLocation(url, in: pane)
#endif
        })
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        present(alert, animated: true)
    }

    @objc func navigateBack() {
        guard !isEditingFileText else { return }
#if targetEnvironment(macCatalyst)
        if let browser = activePane?.onlineBrowser { browser.navigateOnlineBack(); return }
#endif
        activePane?.navigateBack()
    }
    @objc func copyToOtherPane() {
        transferToOtherPane(move: false)
    }
    @objc func moveToOtherPane() {
        transferToOtherPane(move: true)
    }
    func transferToOtherPane(move: Bool) {
        guard !operationInProgress, let pane = activePane else { return }
        let other = pane === leftPane ? rightPane! : leftPane!
#if targetEnvironment(macCatalyst)
        if other.onlineNavigation == nil, let directory = other.currentDirectory,
           directory.isZipEntry() || directory.isZipArchive() {
            updateGlobalStatus(L10n.get("zip_read_only"))
            return
        }
        if pane.onlineNavigation == nil, let directory = pane.currentDirectory,
           directory.isZipEntry() || directory.isZipArchive() {
            if move { updateGlobalStatus(L10n.get("zip_read_only")) }
            else { extractSelection() }
            return
        }
        if let source = pane.onlineBrowser {
            if let target = other.onlineBrowser { target.receiveOnline(source.selection, move: move) }
            else { exportOnlineSelection(source.selection, to: other.currentDirectory, move: move) }
            return
        }
        if let target = other.onlineBrowser {
            let entries = pane.selectedEntries()
            guard entries.allSatisfy({ $0.isPhysical() }) else { updateGlobalStatus(L10n.get("zip_read_only")); return }
            target.receiveLocal(entries.map(\.url), move: move)
            return
        }
#endif
        runFileOperation(sources: pane.selectedEntries(), sourcePane: pane,
                         targetDirectory: other.currentDirectory, move: move)
    }
    @objc func navigateForward() {
        guard !isEditingFileText else { return }
#if targetEnvironment(macCatalyst)
        if let browser = activePane?.onlineBrowser { browser.navigateOnlineForward(); return }
#endif
        activePane?.navigateForward()
    }
    @objc func navigateUp() {
        guard !isEditingFileText else { return }
#if targetEnvironment(macCatalyst)
        if let browser = activePane?.onlineBrowser { browser.navigateOnlineParent(); return }
#endif
        activePane?.navigateUp()
    }

    @objc func openComputerRoot() { openSpecialLocation(URL(fileURLWithPath: "/", isDirectory: true)) }
    @objc func openHomeFolder() { openSpecialLocation(HostFileSystem.homeDirectory) }
    @objc func openDesktopFolder() { openSpecialLocation(HostFileSystem.desktopDirectory) }
    @objc func openDocumentsFolder() {
        openSpecialLocation(HostFileSystem.homeDirectory.appendingPathComponent("Documents", isDirectory: true))
    }
    @objc func openDownloadsFolder() { openSpecialLocation(HostFileSystem.downloadsDirectory) }

    func openSpecialLocation(_ url: URL) {
        guard let pane = activePane else { return }
        openLocation(url, in: pane)
    }

    @objc func switchActivePane() {
        activePane = activePane === leftPane ? rightPane : leftPane
        guard let pane = activePane else { return }
#if targetEnvironment(macCatalyst)
        pane.focusDisplayedFileList()
        if let browser = pane.onlineBrowser {
            if !operationInProgress { updateGlobalStatus(browser.locationTitle) }
            return
        }
        restoreLocalLocationStatus(for: pane)
#else
        if !operationInProgress { updateGlobalStatus(volumeStatus(for: pane.currentDirectory.url)) }
        pane.fileList?.becomeFirstResponder()
#endif
    }

#if targetEnvironment(macCatalyst)
    @objc func selectPreviousFile() { stepFileSelection(forward: false) }
    @objc func selectNextFile() { stepFileSelection(forward: true) }
    func stepFileSelection(forward: Bool) {
        guard let pane = activePane else { return }
        if let browser = pane.onlineBrowser { browser.stepFileSelection(forward: forward) }
        else { pane.stepFileSelection(forward: forward) }
    }
#endif

    @objc func clearSelection() {
#if targetEnvironment(macCatalyst)
        if pendingFilePreparation != nil {
            cancelPendingFilePreparation()
            return
        }
        if let browser = activePane?.onlineBrowser {
            browser.clearOnlineSelection()
            return
        }
#endif
        guard let pane = activePane else { return }
        pane.selectedKeys.removeAll()
        pane.updateSelectionStatus()
        pane.fileList?.reloadData()
    }

    @objc func showNewItemMenu() {
        guard !operationInProgress, presentedViewController == nil else { return }
        let alert = UIAlertController(title: L10n.get("new_item"), message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.get("new_folder"), style: .default) { [weak self, weak alert] _ in
            alert?.dismiss(animated: true) { self?.createFolder() }
        })
        alert.addAction(UIAlertAction(title: L10n.get("new_file"), style: .default) { [weak self, weak alert] _ in
            alert?.dismiss(animated: true) { self?.createFile() }
        })
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        present(alert, animated: true)
    }
    @objc func createFile() {
        guard !operationInProgress, presentedViewController == nil else { return }
#if targetEnvironment(macCatalyst)
        if let browser = activePane?.onlineBrowser { browser.createOnlineFile(); return }
#endif
        guard let pane = activePane, pane.currentDirectory.canWriteDirectory() else {
            updateGlobalStatus(activePane?.currentDirectory?.directoryWriteDenialMessage ?? L10n.get("target_not_writable")); return
        }
        let directory = pane.currentDirectory.url
        let alert = UIAlertController(title: L10n.get("new_file"), message: nil, preferredStyle: .alert)
        alert.addTextField { $0.text = L10n.get("new_file_default"); $0.accessibilityIdentifier = "NewFileName" }
        alert.addAction(UIAlertAction(title: L10n.get("new_file"), style: .default) { [weak self, weak alert] _ in
            guard let self else { return }
            let name = alert?.textFields?.first?.text ?? ""
            guard SafeFileOperations.validNewFileName(name) else {
                self.updateGlobalStatus(L10n.get("invalid_file_name")); return
            }
            let destination = directory.appendingPathComponent(name)
#if targetEnvironment(macCatalyst)
            guard self.allowTransferPaths(writing: [destination]) else { return }
#endif
            do {
#if targetEnvironment(macCatalyst)
                try self.requireDurableOperationHistory()
#endif
                let record = try SafeFileOperations.createEmptyFile(destination)
                self.operationHistory.append(.copy(files: [record]))
#if targetEnvironment(macCatalyst)
                try self.requireDurableOperationHistory()
#endif
                pane.refreshFiles()
                self.updateGlobalStatus(L10n.get("file_created", name))
            } catch { self.updateGlobalStatus(HistoryFailure.presentation(error)) }
        })
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        present(alert, animated: true)
    }
    @objc func createFolder() {
        guard !operationInProgress else { return }
#if targetEnvironment(macCatalyst)
        if let browser = activePane?.onlineBrowser { browser.createOnlineFolder(); return }
#endif
        guard let pane = activePane, pane.currentDirectory.canWriteDirectory() else {
            updateGlobalStatus(activePane?.currentDirectory?.directoryWriteDenialMessage ?? L10n.get("target_not_writable"))
            return
        }
        let alert = UIAlertController(title: L10n.get("new_folder"), message: nil, preferredStyle: .alert)
        alert.addTextField { $0.text = L10n.get("new_folder_name") }
        alert.addAction(UIAlertAction(title: L10n.get("new_folder"), style: .default) { [weak alert] _ in
            guard let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  self.isValidFileName(name) else { return }
            let url = self.uniqueURL(in: pane.currentDirectory.url, name: name)
#if targetEnvironment(macCatalyst)
            guard self.allowTransferPaths(writing: [url]) else { return }
#endif
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                self.operationHistory.append(.copy(files: [FileUndoRecord(source: url, destination: url,
                    replacedBackup: nil, createdDirectory: true)]))
                pane.refreshFiles()
                self.updateGlobalStatus(String(format: L10n.get("folder_created"), url.lastPathComponent))
            } catch {
                self.updateGlobalStatus(String(format: L10n.get("cannot_create_folder"), error.localizedDescription))
            }
        })
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        present(alert, animated: true)
    }
}
