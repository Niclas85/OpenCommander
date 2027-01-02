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

    func openExternal(_ entry: FileEntry) {
#if targetEnvironment(macCatalyst)
        openDesktopFile(entry)
#else
        if entry.mimeType().hasPrefix("image/") {
            let folderEntries = activePane?.visibleEntries ?? [entry]
            openImageViewer(entry, folderEntries: folderEntries)
            return
        }
        do {
            let url = try entry.materializedURLForOpening()
            let controller = UIDocumentInteractionController(url: url)
            controller.delegate = self
            documentInteractionController = controller
            if !controller.presentPreview(animated: true) {
                controller.presentOptionsMenu(from: view.bounds, in: view, animated: true)
            }
            updateGlobalStatus(L10n.get("ready"))
        } catch {
            updateGlobalStatus(L10n.get("cannot_open_file"))
        }
#endif
    }

#if targetEnvironment(macCatalyst)
    func openDesktopFile(_ entry: FileEntry, chooseApplication: Bool = false) {
        guard let bridge = DesktopBridge.shared else {
            updateGlobalStatus(L10n.get("desktop_bridge_unavailable"))
            return
        }
        // Physical files stay at their original URL. The standard application
        // and macOS handle their content/download, just as when Finder opens them.
        prepareDocument(entry, coordinatePhysicalFile: false) { [weak self] url in
            guard let self else { return }
            let completion: (Bool, NSError?) -> Void = { [weak self] opened, error in
                guard let self else { return }
                if let error {
                    let alert = UIAlertController(title: L10n.get("file_open_failed"),
                        message: "\(entry.name())\n\(error.localizedDescription)", preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: L10n.get("open_with"), style: .default) { _ in
                        self.openDesktopFile(entry, chooseApplication: true)
                    })
                    alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
                    if self.presentedViewController == nil { self.present(alert, animated: true) }
                    self.updateGlobalStatus(String(format: L10n.get("error_prefix"), error.localizedDescription))
                } else if opened {
                    self.updateGlobalStatus(String(format: L10n.get("file_handed_to_macos"), entry.name()))
                } else {
                    // The native app picker reports user cancellation as false
                    // without an error. Finish the opening status as well.
                    self.updateGlobalStatus(L10n.get("ready"))
                }
            }
            if chooseApplication {
                bridge.chooseApplication(for: url, title: L10n.get("open_with"), completion: completion)
            } else {
                bridge.openFile(url, application: nil, completion: completion)
            }
        }
    }
#endif

    func previewFile(_ entry: FileEntry, releaseDownload: (() -> Void)? = nil,
                     deletionTitle: String? = nil,
                     openExternally: (() -> Void)? = nil,
                     deleteEntry: ((FileEntry, @escaping (Bool) -> Void) -> Void)? = nil) {
        let lifetime = PreviewDownloadLifetime(releaseDownload)
        guard presentedViewController == nil else { return }
#if targetEnvironment(macCatalyst)
        let privateWebDAVTrash = releaseDownload == nil && entry.isPhysical() && HostFileSystem.usesPrivateWebDAVTrash(entry.url)
        let previewDeletionTitle = deletionTitle ?? (privateWebDAVTrash ? L10n.get("private_trash_title") : nil)
        let mime = entry.mimeType()
        if ["image/", "video/", "audio/"].contains(where: { mime.hasPrefix($0) }) {
            guard presentedViewController == nil else { return }
            let delete = deleteEntry ?? (releaseDownload == nil && entry.isPhysical() ? { [weak self] (file: FileEntry, completion: @escaping (Bool) -> Void) in
                guard let self, !self.operationInProgress else { completion(false); return }
                let toTrash = !HostFileSystem.usesPrivateWebDAVTrash(file.url)
                self.executeDeleteOperation(panes: [], sources: [file], toTrash: toTrash, completion: completion)
            } : nil)
            openImageViewer(entry, folderEntries: releaseDownload == nil ? activePane?.visibleEntries ?? [entry] : [entry],
                            releaseDownload: { _ = lifetime }, deletionTitle: previewDeletionTitle, deleteEntry: delete)
            return
        }
#endif
        let archiveFiles = PreviewTemporaryFiles()
        prepareDocument(entry, coordinatePhysicalFile: true, temporaryRoot: archiveFiles.retainCreatedRoot) { [weak self] url in
            guard let self, self.presentedViewController == nil else { return }
#if targetEnvironment(macCatalyst)
            if BoundedTextPreviewLoader.isCandidate(url) {
                let externalAction: (() -> Void)?
                if let openExternally { externalAction = openExternally }
                else if releaseDownload == nil { externalAction = { [weak self] in self?.openDesktopFile(entry) } }
                else { externalAction = nil }
                let prepareDeletion: (() -> TextPreviewDeleteAction?)?
                if let deleteEntry {
                    prepareDeletion = { { completed in deleteEntry(entry, completed) } }
                } else if releaseDownload == nil, entry.isPhysical() {
                    prepareDeletion = { [weak self] in
                        guard let identity = try? DurableTransferQueue.DeletionIdentity.read(entry.url) else { return nil }
                        return { [weak self] completed in
                            guard let self else { completed(false); return }
                            self.enqueueDesktopDeletion(sources: [entry], toTrash: !privateWebDAVTrash,
                                                        expectedIdentity: identity, completion: completed)
                        }
                    }
                } else { prepareDeletion = nil }
                let preview = BoundedTextPreviewController(url: url, name: entry.name(), openExternally: externalAction,
                    deletionTitle: previewDeletionTitle ?? L10n.get("move_to_trash"), prepareDeletion: prepareDeletion)
                preview.releaseDownload = { _ = lifetime; _ = archiveFiles }
                self.present(preview, animated: true)
                self.updateGlobalStatus(L10n.get("preview"))
                return
            }
            if DesktopBridge.shared?.previewFile(url, closed: { _ = lifetime; _ = archiveFiles }) == true {
                self.updateGlobalStatus(L10n.get("preview"))
                return
            }
            let canPreview = QLPreviewController.canPreviewItem(url as NSURL)
#else
            let canPreview = QLPreviewController.canPreview(url as NSURL)
#endif
            guard canPreview else {
#if !targetEnvironment(macCatalyst)
                if let openExternally {
                    openExternally()
                    return
                }
#endif
                self.updateGlobalStatus(L10n.get("preview_unavailable"))
                return
            }
            var candidates = [url]
#if targetEnvironment(macCatalyst)
            if entry.zipPath == nil {
                candidates = (self.activePane?.visibleEntries ?? []).filter {
                    !$0.isDirectoryLike() && $0.zipPath == nil && QLPreviewController.canPreviewItem($0.url as NSURL)
                }.map { $0.url }
                if !candidates.contains(url) { candidates = [url] }
            }
#endif
            self.documentPreviewURLs = candidates
            let preview = OwnedDocumentPreviewController()
            preview.releaseDownload = { _ = lifetime; _ = archiveFiles }
            preview.dataSource = self
            preview.currentPreviewItemIndex = candidates.firstIndex(of: url) ?? 0
            self.present(preview, animated: true)
        }
    }

    func prepareDocument(_ entry: FileEntry, coordinatePhysicalFile: Bool,
                                 temporaryRoot: ((URL) -> Void)? = nil,
                                 completion: @escaping (URL) -> Void) {
        guard !documentPreparationPending, presentedViewController == nil else { return }
        documentPreparationPending = true
        documentPreparationGeneration += 1
        let generation = documentPreparationGeneration
        let coordinator = NSFileCoordinator()
        updateGlobalStatus(L10n.get("file_opening"))
        DispatchQueue.global(qos: .userInitiated).async {
            let result: Result<URL, Error> = Result {
#if targetEnvironment(macCatalyst)
                if CommanderFileProperties.isLocalExt4(at: entry.url.deletingLastPathComponent()) {
                    try NativeDirectoryContents.validateExt4Path(entry.url, allowingVerifiedCollisions: true)
                    // Coordinated Foundation URLs may normalize a byte-exact
                    // ext4 filename. A local ext4 volume has no file provider.
                    return try entry.materializedURLForOpening(temporaryRoot: temporaryRoot)
                }
#endif
                if entry.zipPath == nil && !coordinatePhysicalFile { return entry.url }
                var accessError: NSError?
                var prepared: Result<URL, Error>?
                coordinator.coordinate(readingItemAt: entry.url, options: .withoutChanges,
                    error: &accessError) { url in
                    prepared = Result { try entry.materializedURLForOpening(sourceURL: url, temporaryRoot: temporaryRoot) }
                }
                if let accessError { throw accessError }
                guard let prepared else { throw CocoaError(.fileReadUnknown) }
                return try prepared.get()
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.documentPreparationGeneration == generation else { return }
                self.documentPreparationPending = false
                switch result {
                case .success(let url): completion(url)
                case .failure(let error):
                    self.updateGlobalStatus(String(format: L10n.get("error_prefix"), error.localizedDescription))
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, self.documentPreparationPending,
                  self.documentPreparationGeneration == generation else { return }
            self.documentPreparationGeneration += 1
            self.documentPreparationPending = false
            coordinator.cancel()
            self.updateGlobalStatus(L10n.get("file_open_slow"))
        }
    }

    func openImageViewer(_ selected: FileEntry, folderEntries: [FileEntry], releaseDownload: (() -> Void)? = nil,
                         deletionTitle: String? = nil,
                         deleteEntry: ((FileEntry, @escaping (Bool) -> Void) -> Void)? = nil) {
#if targetEnvironment(macCatalyst)
        var images = folderEntries.filter { entry in
            !entry.isDirectoryLike() && ["image/", "video/", "audio/"].contains(where: { entry.mimeType().hasPrefix($0) })
        }
#else
        var images = folderEntries.filter { !$0.isDirectoryLike() && $0.mimeType().hasPrefix("image/") }
#endif
        var selectedIndex = images.firstIndex(where: { $0.key() == selected.key() })
        if selectedIndex == nil {
            images.append(selected)
            selectedIndex = images.indices.last
        }
        guard let index = selectedIndex else { releaseDownload?(); return }
        let viewer = ImageViewerViewController(entries: images.map(ImageViewerItem.local), initialIndex: index)
        viewer.releaseDownload = releaseDownload
        if let deleteEntry {
            viewer.deleteEntry = { item, completed in
                guard case .local(let entry) = item else { completed(false); return }
                deleteEntry(entry, completed)
            }
        }
        if let deletionTitle { viewer.deletionTitle = deletionTitle }
        viewer.modalPresentationStyle = .fullScreen
        viewer.modalTransitionStyle = .crossDissolve
        present(viewer, animated: true)
    }

#if targetEnvironment(macCatalyst)
    func openOnlineMedia(_ selected: OneDriveItem, entries: [OneDriveItem], deletionTitle: String,
                         download: @escaping (OneDriveItem, @escaping OnlinePreviewLimits.Progress) async throws -> URL,
                         delete: @escaping (OneDriveItem, @escaping (Bool) -> Void) -> Void) {
        guard presentedViewController == nil, let index = entries.firstIndex(where: { $0.id == selected.id }) else { return }
        let viewer = ImageViewerViewController(entries: entries.map(ImageViewerItem.online), initialIndex: index)
        viewer.downloadOnline = download
        viewer.deletionTitle = deletionTitle
        viewer.deleteEntry = { item, completed in
            guard case .online(let entry) = item else { completed(false); return }
            delete(entry, completed)
        }
        viewer.modalPresentationStyle = .fullScreen
        viewer.modalTransitionStyle = .crossDissolve
        present(viewer, animated: true)
    }
#endif

    // Folder open events are kept in-app; never forward them back to the default
    // handler (which may be this app), avoiding a Launch Services recursion.
    func openIncomingFolder(_ url: URL) -> Bool {
        guard let pane = activePane ?? leftPane else { return false }
#if targetEnvironment(macCatalyst)
        guard canNavigate(pane), url.isFileURL, url.path.hasPrefix("/"), !url.path.contains("\0"),
              url.host == nil || url.host == "" || url.host?.lowercased() == "localhost" else { return false }
        let revision = pane.navigationRevision
        updateGlobalStatus(L10n.get("directory_loading"))
        locationPreparation.prepare(slot: pane.title, read: { () -> (DesktopPreparedFolder, DesktopLocationOpenMetadata)? in
            guard let folder = DesktopPreparedFolder.requested(url, isOpenable: Self.isOpenableDirectory) else { return nil }
            return (folder, DesktopLocationOpenMetadata.readDirectoryMetadata(folder.url, treePath: folder.treePath))
        }, isCurrent: { [weak self, weak pane] in
            guard let self, let pane else { return false }
            return pane.navigationRevision == revision && self.canNavigate(pane)
        }, completion: { [weak self, weak pane] result in
            guard let self, let pane else { return }
            guard let (folder, metadata) = result else {
                if self.activePane === pane { self.updateGlobalStatus(L10n.get("path_not_found")) }
                return
            }
            if let scope = folder.takeScope() { self.securityScopedURLs.append(scope) }
            self.finishOpeningLocation(folder.url, in: pane, persistPath: true,
                                       preparedTreePath: metadata.treePath, status: metadata.status)
        })
        // The Launch Services/IPC reply acknowledges receipt. The file system
        // result is applied or reported later in the selected pane.
#else
        let scoped = url.startAccessingSecurityScopedResource()
        guard Self.isOpenableDirectory(url) else {
            if scoped { url.stopAccessingSecurityScopedResource() }
            return false
        }
        if scoped { securityScopedURLs.append(url) }
        showStorageSourcesOnAppearance = false
        openLocation(url, in: pane)
#endif
        return true
    }

    static func isOpenableDirectory(_ url: URL) -> Bool {
        HostFileSystem.isDirectory(url) &&
            (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) != true
    }

#if targetEnvironment(macCatalyst)
    @objc func showFolderDefaultPreferences() {
        presentFolderDefaultChoice(firstRun: false)
    }

    func presentFolderDefaultChoice(firstRun: Bool) {
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: L10n.get("folder_default_title"),
            message: L10n.get("folder_default_message"), preferredStyle: .alert)
        func rememberChoice() {
            UserDefaults.commander.set(true, forKey: "mac_folder_default_prompt_v1")
        }
        alert.addAction(UIAlertAction(title: L10n.get("folder_default_accept"), style: .default) { _ in
            rememberChoice()
            self.dismiss(animated: true) {
                self.changeFolderDefault(to: Bundle.main.bundleURL, continueOnboarding: firstRun)
            }
        })
        if !firstRun {
            alert.addAction(UIAlertAction(title: L10n.get("folder_default_finder"), style: .default) { _ in
                self.dismiss(animated: true) {
                    self.changeFolderDefault(to: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
                }
            })
        }
        alert.addAction(UIAlertAction(title: L10n.get("later"), style: .cancel) { _ in
            rememberChoice()
            if firstRun { self.dismiss(animated: true) { self.maybeShowFirstRunHelp() } }
        })
        present(alert, animated: true)
    }

    func changeFolderDefault(to application: URL, continueOnboarding: Bool = false) {
        let onDismiss: (() -> Void)? = continueOnboarding ? { [weak self] in self?.maybeShowFirstRunHelp() } : nil
#if DEBUG
        if CommanderRuntimeHooks.isFolderOnboardingFixture {
            // The fixture exercises the visible rejection and never changes a host association.
            showScrollableDialog(title: L10n.get("folder_default_title"),
                                 message: L10n.get("folder_default_unverified"), onDismiss: onDismiss)
            return
        }
#endif
        guard let bridge = DesktopBridge.shared else {
            showScrollableDialog(title: L10n.get("folder_default_title"),
                                 message: L10n.get("desktop_bridge_unavailable"), onDismiss: onDismiss)
            return
        }
        bridge.setFolderApplication(application) { [weak self] error in
            guard let self else { return }
            let message = error?.domain == "OpenCommander.FolderAssociation"
                ? L10n.get("folder_default_unverified")
                : error?.localizedDescription ?? L10n.get("folder_default_success")
            self.showScrollableDialog(title: L10n.get("folder_default_title"), message: message, onDismiss: onDismiss)
        }
    }
#endif

    func maybeShowFirstRunHelp() {
#if targetEnvironment(macCatalyst)
        if CommanderProfile.alternate != nil {
#if DEBUG
            guard CommanderRuntimeHooks.isFolderOnboardingFixture else { return }
#else
            return
#endif
        }
        if !UserDefaults.commander.bool(forKey: "mac_folder_default_prompt_v1") {
            DispatchQueue.main.async { self.presentFolderDefaultChoice(firstRun: true) }
            return
        }
        let fullDiskKey = "mac_full_disk_access_onboarding_shown"
        DispatchQueue.global(qos: .utility).async {
            let status = HostFileSystem.fullDiskAccessStatus()
            DispatchQueue.main.async {
                self.fullDiskAccessStatus = status
                if status == .granted {
                    UserDefaults.commander.set(true, forKey: fullDiskKey)
                    self.maybeShowGeneralFirstRunHelp()
                } else if !UserDefaults.commander.bool(forKey: fullDiskKey) {
                    UserDefaults.commander.set(true, forKey: fullDiskKey)
                    self.showFullDiskAccessOnboarding()
                } else {
                    self.maybeShowGeneralFirstRunHelp()
                }
            }
        }
#else
        showStorageSourcesOnAppearance = [leftPane.title, rightPane.title].allSatisfy { title in
            UserDefaults.commander.data(forKey: bookmarkKey(forPane: title)) == nil
        }
#endif
    }

    func maybeShowGeneralFirstRunHelp() {
        let key = "onboarding_shown"
        guard !UserDefaults.commander.bool(forKey: key) else { return }
        UserDefaults.commander.set(true, forKey: key)
        DispatchQueue.main.async { self.showHelpDialog() }
    }
    
    func selectedPanes() -> [CommanderPane] {
#if targetEnvironment(macCatalyst)
        guard let pane = activePane, pane.onlineNavigation == nil, !pane.selectedKeys.isEmpty else { return [] }
        return [pane]
#else
        if let active = activePane, !active.selectedKeys.isEmpty {
            return [active]
        }
        var panes: [CommanderPane] = []
        if !leftPane.selectedKeys.isEmpty { panes.append(leftPane) }
        if !rightPane.selectedKeys.isEmpty { panes.append(rightPane) }
        return panes
#endif
    }
    
    func selectedEntriesFromPanes(_ panes: [CommanderPane]) -> [FileEntry] {
        var entries: [FileEntry] = []
        for pane in panes {
            for entry in pane.visibleEntries {
                if pane.selectedKeys.contains(entry.key()) {
                    entries.append(entry)
                }
            }
        }
        return entries
    }
    
    func updateGlobalStatus(_ msg: String) {
#if targetEnvironment(macCatalyst)
        globalStatusRevision &+= 1
#endif
        globalStatus.text = msg
    }

    func showProgress(_ message: String, progress: Int, cancellable: Bool = false, indeterminate: Bool = false,
                      navigationOwner: UIViewController? = nil, independentDeletionReservation: CommanderLocalReservation? = nil,
                      onCancel: (() -> Void)? = nil) {
#if targetEnvironment(macCatalyst)
        operationNavigationOwner = navigationOwner as? OneDriveBrowser
        operationDeletionReservation = operationNavigationOwner == nil ? nil : independentDeletionReservation?.including(writing: [
            FileManager.default.temporaryDirectory, desktopDataDirectory,
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("OpenCommander"),
            HostFileSystem.homeDirectory.appendingPathComponent("Library/Application Support/OpenCommander")
        ])
        transferQueue?.setForegroundOperationActive(true, independentDeletions: operationDeletionReservation)
#endif
        operationProgressTimer?.invalidate()
        operationStartedAt = Date(); operationProgressMessage = message
        operationProgressTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] timer in
            guard let self, self.operationInProgress, let start = self.operationStartedAt else { timer.invalidate(); return }
            let german = (UserDefaults.commander.string(forKey: "language") ?? Locale.current.language.languageCode?.identifier ?? "en").hasPrefix("de")
            self.progressText.text = self.operationProgressMessage + " · " + (german ? "Dauer: " : "Elapsed: ") + CommanderDuration.format(Date().timeIntervalSince(start), german: german)
        }
        operationInProgress = true
        operationCancellation.reset()
        view.subviews.forEach {
#if targetEnvironment(macCatalyst)
            if allowsOperationNavigation { return }
            if $0 === settingsPanel?.view || $0 === transferPanel?.view || $0 === helpPanel?.view || $0 === cloudWizard?.view { return }
#endif
            $0.isUserInteractionEnabled = false
        }
#if targetEnvironment(macCatalyst)
        if allowsOperationNavigation {
            desktopActionToolbar?.isUserInteractionEnabled = true
            historyPanel?.isUserInteractionEnabled = false
            for pane in [leftPane, rightPane].compactMap({ $0 }) {
                pane.setNavigationInteractionEnabled(canNavigate(pane))
            }
        }
        operationSettingsButton?.removeFromSuperview()
        let settingsAccess = miniButton(label: L10n.get("location_settings"))
        settingsAccess.accessibilityIdentifier = "TransferSettingsButton"
        settingsAccess.addTarget(self, action: #selector(showLocationSettings), for: .touchUpInside)
        view.addSubview(settingsAccess)
        NSLayoutConstraint.activate([
            settingsAccess.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            settingsAccess.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8)])
        operationSettingsButton = settingsAccess
        operationHelpButton?.removeFromSuperview()
        let helpAccess = miniButton(label: L10n.get("help"))
        helpAccess.accessibilityIdentifier = "TransferHelpButton"
        helpAccess.addTarget(self, action: #selector(showHelpDialog), for: .touchUpInside)
        view.addSubview(helpAccess)
        NSLayoutConstraint.activate([
            helpAccess.trailingAnchor.constraint(equalTo: settingsAccess.leadingAnchor, constant: -8),
            helpAccess.topAnchor.constraint(equalTo: settingsAccess.topAnchor)])
        operationHelpButton = helpAccess
#endif
        if cancellable {
            let button = miniButton(label: L10n.get("cancel"))
            button.accessibilityIdentifier = "CancelFileOperation"
            button.addAction(UIAction { [weak self, weak button] _ in
                self?.operationCancellation.cancel()
                self?.operationReadCoordinator?.cancel()
                onCancel?()
                button?.isEnabled = false
            }, for: .touchUpInside)
            view.addSubview(button)
            NSLayoutConstraint.activate([
                button.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
                button.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8)])
            cancelOperationButton = button
        }
        progressText.text = message
        progressBar.isHidden = indeterminate
        if indeterminate { progressActivity.startAnimating() } else { progressActivity.stopAnimating() }
        progressBar.progress = Float(progress) / 100
        updateGlobalStatus(message)
#if targetEnvironment(macCatalyst)
        updateDesktopActions()
#endif
    }

    func updateProgress(progress: Int) {
        progressActivity.stopAnimating()
        progressBar.isHidden = false
        progressBar.progress = Float(max(0, min(100, progress))) / 100
    }

    func updateTransferProgress(_ message: String, progress: Int?) {
        operationProgressMessage = message
        if let progress {
            updateProgress(progress: progress)
        } else {
            progressBar.isHidden = true
        }
        progressActivity.startAnimating() // current item can still be waiting on a provider
        progressText.text = message
        updateGlobalStatus(message)
    }

    func finishProgress(_ message: String) {
#if targetEnvironment(macCatalyst)
        operationNavigationOwner = nil
        operationDeletionReservation = nil
        desktopActionToolbar?.isUserInteractionEnabled = true
        historyPanel?.isUserInteractionEnabled = true
        for pane in [leftPane, rightPane].compactMap({ $0 }) { pane.setNavigationInteractionEnabled(true) }
        transferQueue?.setForegroundOperationActive(false)
#endif
        operationProgressTimer?.invalidate(); operationProgressTimer = nil; operationStartedAt = nil
        progressActivity.stopAnimating()
        operationReadCoordinator = nil
        operationInProgress = false
#if targetEnvironment(macCatalyst)
        cloudTransferSession?.refresh()
#endif
        cancelOperationButton?.removeFromSuperview()
        cancelOperationButton = nil
#if targetEnvironment(macCatalyst)
        operationSettingsButton?.removeFromSuperview(); operationSettingsButton = nil
        operationHelpButton?.removeFromSuperview(); operationHelpButton = nil
#endif
        view.subviews.forEach { $0.isUserInteractionEnabled = true }
        progressText.text = nil
        progressBar.progress = 1
        progressBar.isHidden = true
        updateGlobalStatus(message)
#if targetEnvironment(macCatalyst)
        updateDesktopActions()
        applyDeferredAppearanceIfReady()
#endif
    }

    func refreshAllPanes(clearSelectionIn panes: [CommanderPane]) {
        panes.forEach { $0.selectedKeys.removeAll() }
        leftPane.reloadTreeKeepingExpansion()
        rightPane.reloadTreeKeepingExpansion()
        leftPane.refreshFiles()
        rightPane.refreshFiles()
        rebuildHistoryPanel()
    }

    func uniqueURL(in directory: URL, name: String) -> URL {
        let fm = FileManager.default
        let source = name as NSString
        let stem = source.deletingPathExtension
        let ext = source.pathExtension
        var candidate = directory.appendingPathComponent(name)
        var index = 2
        while fm.fileExists(atPath: candidate.path) {
            let candidateName = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            candidate = directory.appendingPathComponent(candidateName)
            index += 1
        }
        return candidate
    }

    func operationLabel(_ operation: OperationType) -> String {
        switch operation {
        case .delete(let files): return String(format: L10n.get("delete_label"), files.count)
        case .move(let files): return String(format: L10n.get("move_label"), files.count)
        case .copy(let files):
            if files.count == 1, files[0].createdDirectory == true { return L10n.get("new_folder") }
            if files.count == 1, files[0].createdFile == true { return L10n.get("new_file") }
            return String(format: L10n.get("copy_label"), files.count)
        case .zip: return String(format: L10n.get("zip_label"), 1)
        case .rename(let record): return String(format: L10n.get("renamed_item"), record.destination.lastPathComponent)
        case .cloud(let record): return record.displayAction
        }
    }
    
    @objc func confirmDeleteSelection() { presentDeleteSelection(permanent: false) }
    func presentDeleteSelection(permanent: Bool) {
#if targetEnvironment(macCatalyst)
        guard !operationInProgress || canRequestIndependentLocalDeletion else { return }
#else
        guard !operationInProgress else { return }
#endif
#if targetEnvironment(macCatalyst)
        if let browser = activePane?.onlineBrowser { browser.deleteOnlineSelection(); return }
#endif
        let panes = selectedPanes()
        if panes.isEmpty {
            updateGlobalStatus(L10n.get("no_file_selected"))
            return
        }
        let sources = selectedEntriesFromPanes(panes)
        if sources.isEmpty {
            updateGlobalStatus(L10n.get("no_readable_selection"))
            return
        }
        
        if sources.contains(where: { !$0.isPhysical() }) {
            updateGlobalStatus(L10n.get("zip_read_only"))
            return
        }

#if targetEnvironment(macCatalyst)
        let cloudTargets = sources.compactMap { HostFileSystem.syncedCloudTrashTarget($0.url) }
        if cloudTargets.count == sources.count {
            let title = L10n.get("move_to_trash")
            let selection = FileConfirmationSummary.message(for: sources) { $0.name() }
            let providers = Set(cloudTargets.map(\.provider)).sorted().map(CloudConnection.displayName(for:))
            let restore = L10n.get("cloud_provider_restore", providers.joined(separator: ", "))
            let alert = UIAlertController(title: title, message: selection + "\n\n" + restore, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: title, style: .destructive) { [weak self] _ in
                self?.trashSyncedCloudItems(cloudTargets, expectedIdentity: nil, completion: { _ in })
            })
            alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
            present(alert, animated: true)
            return
        }
        chooseDeletion(sources, permanent: permanent)
#else
        let alert = UIAlertController(title: L10n.get("delete_title"), message: String(format: L10n.get("delete_message"), sources.count), preferredStyle: .alert)
        let privateRemovalTitle = L10n.get("delete_permanent"), systemRemovalTitle = L10n.get("trash")
        let offersSystemRemoval = true
        alert.addAction(UIAlertAction(title: privateRemovalTitle, style: .destructive, handler: { _ in
            self.executeDeleteOperation(panes: panes, sources: sources, toTrash: false)
        }))
        if offersSystemRemoval {
            alert.addAction(UIAlertAction(title: systemRemovalTitle, style: .default, handler: { _ in
                self.executeDeleteOperation(panes: panes, sources: sources, toTrash: true)
            }))
        }
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel, handler: nil))
        self.present(alert, animated: true)
#endif
    }
    
#if targetEnvironment(macCatalyst)
    func enqueueDesktopDeletion(sources: [FileEntry], toTrash: Bool,
                                        expectedIdentity: DurableTransferQueue.DeletionIdentity? = nil,
                                        confirmedIdentities: [DurableTransferQueue.DeletionIdentity?]? = nil,
                                        forgetLocationAfterDeletion: Bool = false,
                                        completion: @escaping (Bool) -> Void) {
        guard !sources.isEmpty, sources.allSatisfy({ $0.isPhysical() }), let queue = transferQueue else { completion(false); return }
        guard expectedIdentity == nil || sources.count == 1 else { completion(false); return }
        if toTrash && !forgetLocationAfterDeletion {
            let targets = sources.compactMap { HostFileSystem.syncedCloudTrashTarget($0.url) }
            if targets.count == sources.count {
                trashSyncedCloudItems(targets, expectedIdentity: expectedIdentity, completion: completion)
                return
            }
        }
        guard forgetLocationAfterDeletion || !sources.contains(where: { HostFileSystem.needsOnlineTrash($0.url) }) else {
            let message = L10n.get("cloud_trash_open_online")
            updateGlobalStatus(message)
            let alert = UIAlertController(title: L10n.get("move_to_trash"), message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: L10n.get("ok"), style: .default))
            present(alert, animated: true)
            completion(false)
            return
        }
        if toTrash, let source = sources.first(where: { HostFileSystem.usesPrivateWebDAVTrash($0.url) }) {
            updateGlobalStatus(L10n.get("cannot_move_to_trash", source.name()) + " · " + L10n.get("private_trash_title"))
            completion(false)
            return
        }
        if operationInProgress {
            guard operationDeletionReservation?.isValid == true, allowsOperationNavigation else { completion(false); return }
        }
        let batchID = UUID()
        let batch = CommanderDeletionBatch(count: sources.count) { [weak self] success in
            self?.deletionBatches.removeValue(forKey: batchID)
            completion(success)
        }
        deletionBatches[batchID] = batch
        for (index, source) in sources.enumerated() {
            queue.enqueueDeletion(source: source.url, toTrash: toTrash, batchID: batchID,
                                  expectedIdentity: confirmedIdentities?[index] ?? expectedIdentity,
                                  forgetLocationAfterDeletion: forgetLocationAfterDeletion, centralized: true) { [weak self, weak batch] id in
                guard let self, let batch else { return }
                batch.admitted(id); batch.observe(self.transferJobs)
            }
        }
        showTransferQueue(); updateGlobalStatus(L10n.get("transfer_delete_queued"))
    }

    private func trashSyncedCloudItems(_ targets: [HostFileSystem.SyncedCloudTrashTarget],
                                       expectedIdentity: DurableTransferQueue.DeletionIdentity?,
                                       completion: @escaping (Bool) -> Void) {
        guard let bridge = DesktopBridge.shared else {
            updateGlobalStatus(L10n.get("desktop_bridge_unavailable"))
            completion(false)
            return
        }
        let sources = targets.map(\.url)
        guard !operationInProgress, allowForegroundCloudMutation(), allowTransferPaths(writing: sources),
              let coordinator = transferCoordinator else { completion(false); return }
        let key = CommanderTransferCoordinator.Key(owner: .local, id: UUID())
        guard coordinator.acquire(key, claim: .init(local: CommanderLocalReservation(writing: sources))) else {
            updateGlobalStatus(L10n.get("transfer_paths_busy"))
            completion(false)
            return
        }
        let title = L10n.get("move_to_trash")
        showProgress(title, progress: 0, indeterminate: true)
        Task {
            defer { coordinator.release(key) }
            var firstFailure: String?
            for (index, target) in targets.enumerated() {
                let source = target.url
                let destination = L10n.get("cloud_provider_trash", CloudConnection.displayName(for: target.provider))
                var record = CloudOperationRecord(action: title, source: source.path, destination: destination,
                                                  actionKey: "move_to_trash", identifier: UUID().uuidString)
                do {
                    try await Task.detached(priority: .userInitiated) {
                        let selected = try DurableTransferQueue.DeletionIdentity.read(source)
                        guard selected.kind != UInt32(S_IFLNK), expectedIdentity == nil || selected == expectedIdentity else {
                            throw DurableFileCopy.Failure.changedSource
                        }
                        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                            bridge.verifyFileProviderItem(source, inDomainRoot: target.domainRoot) { error in
                                if let error { continuation.resume(throwing: error) }
                                else { continuation.resume() }
                            }
                        }
                        guard HostFileSystem.syncedCloudTrashTarget(source) == target,
                              try DurableTransferQueue.DeletionIdentity.read(source) == selected else {
                            throw DurableFileCopy.Failure.changedSource
                        }
                        if target.provider == "dropbox" || target.provider == "onedrive" {
                            try HostFileSystem.trashUploadedProviderItem(source, expectedIdentity: selected)
                        } else {
                            try FileManager.default.trashItem(at: source, resultingItemURL: nil)
                        }
                    }.value
                } catch {
                    record.status = "failed"
                    record.failure = HistoryFailure(error)
                    if firstFailure == nil {
                        firstFailure = L10n.get("cannot_move_to_trash", FileConfirmationSummary.name(source.lastPathComponent)) + "\n" + error.localizedDescription
                    }
                }
                operationHistory.append(.cloud(record: record))
                updateProgress(progress: (index + 1) * 100 / sources.count)
            }
            refreshAllPanes(clearSelectionIn: [leftPane, rightPane].compactMap { $0 })
            finishProgress(firstFailure ?? L10n.get("transfer_external_sync_unverified"))
            if let firstFailure { enqueueOperationNotice(title: title, message: firstFailure) }
            completion(firstFailure == nil)
        }
    }
#endif
    func executeDeleteOperation(panes: [CommanderPane], sources: [FileEntry], toTrash: Bool, completion: @escaping (Bool) -> Void = { _ in }) {
#if targetEnvironment(macCatalyst)
        enqueueDesktopDeletion(sources: sources, toTrash: toTrash, completion: completion)
#else
        guard !operationInProgress else { completion(false); return }

        showProgress(String(format: L10n.get("deleting_items"), sources.count), progress: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            var records: [FileUndoRecord] = []
            var failure: Error?
            for (index, source) in sources.enumerated() {
                let url = source.url
                do {
                    if toTrash {
#if targetEnvironment(macCatalyst)
                        var resultingURL: NSURL?
                        try fm.trashItem(at: url, resultingItemURL: &resultingURL)
                        guard let trashedURL = resultingURL as URL? else {
                            throw NSError(
                                domain: "OpenCommander",
                                code: 3,
                                userInfo: [NSLocalizedDescriptionKey: String(format: L10n.get("cannot_move_to_trash"), url.lastPathComponent)]
                            )
                        }
                        records.append(FileUndoRecord(source: url, destination: trashedURL, replacedBackup: nil))
#else
                        let parent = url.deletingLastPathComponent()
                        let trashDirectory = parent.appendingPathComponent(".OpenCommanderTrash", isDirectory: true)
                        guard url.standardizedFileURL != trashDirectory.standardizedFileURL,
                              !trashDirectory.standardizedFileURL.path.hasPrefix(url.standardizedFileURL.path + "/") else {
                            throw NSError(
                                domain: "OpenCommander",
                                code: 3,
                                userInfo: [NSLocalizedDescriptionKey: String(format: L10n.get("cannot_move_to_trash"), url.lastPathComponent)]
                            )
                        }
                        try fm.createDirectory(at: trashDirectory, withIntermediateDirectories: true)
                        let trashedURL = self.uniqueURL(in: trashDirectory, name: url.lastPathComponent)
                        try fm.moveItem(at: url, to: trashedURL)
                        records.append(FileUndoRecord(source: url, destination: trashedURL, replacedBackup: nil))
#endif
                    } else {
                        // Keep undo data on the source volume, not in purgeable /tmp.
                        let backupRoot = url.deletingLastPathComponent()
                            .appendingPathComponent(".OpenCommanderUndo-\(UUID().uuidString)", isDirectory: true)
                        try fm.createDirectory(at: backupRoot, withIntermediateDirectories: false)
                        let backup = self.uniqueURL(in: backupRoot, name: url.lastPathComponent)
                        try fm.moveItem(at: url, to: backup)
                        records.append(FileUndoRecord(source: url, destination: backup, replacedBackup: nil))
                    }
                } catch {
                    failure = error
                    break
                }
                let progress = Int((Double(index + 1) / Double(max(1, sources.count))) * 100)
                DispatchQueue.main.async { self.updateProgress(progress: progress) }
            }
            DispatchQueue.main.async {
                if !records.isEmpty { self.operationHistory.append(.delete(files: records)) }
                self.refreshAllPanes(clearSelectionIn: panes)
                if let failure {
                    self.finishProgress(L10n.get("error_prefix").replacingOccurrences(of: "%@", with: failure.localizedDescription))
                } else {
                    let key = toTrash ? "trashed_items" : "deleted_items"
                    self.finishProgress(String(format: L10n.get(key), records.count))
                }
                completion(failure == nil && records.count == sources.count)
            }
        }
#endif
    }
    
    @objc func showCommanderToolsMenu() {
        guard !operationInProgress, presentedViewController == nil else { return }
        let alert = UIAlertController(title: L10n.get("commander_tools"), message: nil, preferredStyle: .alert)
#if targetEnvironment(macCatalyst)
        alert.addAction(UIAlertAction(title: L10n.get("columns_configure"), style: .default) { _ in
            let settings = CommanderColumnSettings(style: .insetGrouped)
            let controller = UINavigationController(rootViewController: settings)
            controller.modalPresentationStyle = .formSheet
            controller.overrideUserInterfaceStyle = self.darkMode ? .dark : .light
            self.present(controller, animated: true)
        })
        alert.addAction(UIAlertAction(title: DrawingComparisonController.titleText, style: .default) { _ in
            self.showDrawingComparison()
        })
        alert.addAction(UIAlertAction(title: DuplicateSearchController.menuTitle, style: .default) { _ in
            let controller = DuplicateSearchController(owner: self)
            controller.overrideUserInterfaceStyle = self.darkMode ? .dark : .light
            self.present(controller, animated: true)
        })
#endif
        alert.addAction(UIAlertAction(title: L10n.get("commander_compare"), style: .default) { _ in self.showCommanderCompare() })
        alert.addAction(UIAlertAction(title: L10n.get("commander_rename"), style: .default) { _ in self.showCommanderRename() })
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        present(alert, animated: true)
    }
#if targetEnvironment(macCatalyst)
    func showDrawingComparison() {
        guard !operationInProgress, let leftPane, let rightPane else { return }
        func selected(_ pane: CommanderPane) -> [URL] {
            pane.selectedEntries().filter { $0.isPhysical() && !$0.isUpButton }.map(\.url)
        }
        let controller = DrawingComparisonController(left: selected(leftPane), right: selected(rightPane),
                                                     activeLeft: activePane === leftPane)
        controller.overrideUserInterfaceStyle = darkMode ? .dark : .light
        if let current = presentedViewController {
            current.dismiss(animated: false) { self.present(controller, animated: true) }
        } else { present(controller, animated: true) }
    }
#endif
    @objc func showCommanderSearch() { showCommanderTool(.search) }
    @objc func showCommanderCompare() { showCommanderTool(.compare) }
    @objc func showCommanderRename() { showCommanderTool(.rename) }
    func showCommanderTool(_ mode: CommanderToolsController.Mode) {
        guard !operationInProgress, let pane = activePane else { return }
        if mode == .rename, renameRecoveryInProgress || renameRecoveryFailed {
            updateGlobalStatus(L10n.get(renameRecoveryFailed ? "rename_recovery_failed" : "rename_recovery_loading")); return
        }
#if targetEnvironment(macCatalyst)
        // Check non-online sides before routing a mixed cloud/local comparison.
        // Otherwise a physical archive file could be treated as an empty tree.
        if mode == .compare,
           (leftPane.onlineBrowser == nil && !leftPane.currentDirectory.isPhysicalDirectory()) ||
           (rightPane.onlineBrowser == nil && !rightPane.currentDirectory.isPhysicalDirectory()) {
            updateGlobalStatus(L10n.get("commander_local_only")); return
        }
        if let browser = pane.onlineBrowser ?? (mode == .compare ? (leftPane.onlineBrowser ?? rightPane.onlineBrowser) : nil) {
            guard let controller = browser.commanderTool(mode, left: leftPane.onlineBrowser, right: rightPane.onlineBrowser,
                leftURL: leftPane.currentDirectory.url, rightURL: rightPane.currentDirectory.url) else {
                updateGlobalStatus(L10n.get("commander_select")); return
            }
            controller.overrideUserInterfaceStyle = darkMode ? .dark : .light
            controller.modalPresentationStyle = .formSheet; controller.preferredContentSize = CGSize(width: 940, height: 720)
            if let presented = presentedViewController { presented.dismiss(animated: false) { self.present(controller, animated: true) } }
            else { present(controller, animated: true) }
            return
        }
#endif
        // An archive root is a physical file, not a physical directory. Do not
        // pass its .zip URL to folder tools or admit an archive in either side
        // of a comparison. Online providers have already been routed above.
        guard pane.currentDirectory.isPhysicalDirectory(),
              mode != .compare || (leftPane.currentDirectory.isPhysicalDirectory() && rightPane.currentDirectory.isPhysicalDirectory()) else {
            updateGlobalStatus(L10n.get("commander_local_only")); return
        }
        let selection = pane.selectedEntries().sorted { $0.name().localizedStandardCompare($1.name()) == .orderedAscending }
        if mode == .rename && (selection.isEmpty || !selection.allSatisfy { $0.isPhysical() }) {
            updateGlobalStatus(L10n.get("commander_select")); return
        }
        let controller = CommanderToolsController(mode: mode,
            root: mode == .compare ? leftPane.currentDirectory.url : pane.currentDirectory.url,
            other: rightPane.currentDirectory.url, selected: selection.map(\.url),
            hidden: UserDefaults.commander.bool(forKey: "show_hidden_files"))
        controller.overrideUserInterfaceStyle = darkMode ? .dark : .light
        controller.modalPresentationStyle = .formSheet
        controller.preferredContentSize = CGSize(width: 940, height: 720)
        controller.renameJournalRoot = renameJournalRoot
        controller.onOpen = { [weak self, weak pane] url in
            guard let self, let pane else { return }
            pane.openDirectory(FileEntry(url: url.deletingLastPathComponent(), parent: nil))
            self.updateGlobalStatus(url.lastPathComponent)
        }
        controller.onRename = { [weak self, weak pane] records in
            guard let self, let pane else { return }
            if !records.isEmpty { self.operationHistory.append(.move(files: records)) }
            self.refreshAllPanes(clearSelectionIn: [pane])
        }
#if targetEnvironment(macCatalyst)
        controller.onWillRename = { [weak self] paths in
            guard let self, self.allowTransferPaths(writing: paths) else { return false }
            self.transferQueue?.setForegroundOperationActive(true)
            return true
        }
        controller.onDidFinishRename = { [weak self] in self?.transferQueue?.setForegroundOperationActive(false) }
#endif
        // Menu actions dismiss their alert before presenting the tool sheet.
        if let presented = presentedViewController {
            presented.dismiss(animated: false) { self.present(controller, animated: true) }
        } else { present(controller, animated: true) }
    }

    @objc func showRenameDialog() {
#if targetEnvironment(macCatalyst)
        if let browser = activePane?.onlineBrowser { browser.renameOnlineSelection(); return }
#endif
        let panes = selectedPanes()
        let sources = selectedEntriesFromPanes(panes)
        if sources.count != 1 {
            updateGlobalStatus(L10n.get("rename_single_selection"))
            return
        }
        
        let source = sources[0]
        guard source.isPhysical() else {
            updateGlobalStatus(L10n.get("zip_read_only"))
            return
        }
        
        let title = L10n.get("rename_title")
        let cancelTitle = L10n.get("cancel")
        let confirm: (String?) -> Void = { [weak self] input in
            guard let self, let input else { return }
            let newName = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard self.isValidFileName(newName) else {
                self.updateGlobalStatus(L10n.get("rename_invalid_name"))
                return
            }
            self.startRename(source: source, newName: newName, panes: panes)
        }
#if targetEnvironment(macCatalyst)
        if DesktopBridge.shared?.promptForRename(initialName: source.name(), title: title,
                                                 cancelTitle: cancelTitle, completion: confirm) == true { return }
#endif
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { textField in
            textField.text = source.name()
        }
        alert.addAction(UIAlertAction(title: title, style: .default, handler: { [weak alert] _ in
            confirm(alert?.textFields?.first?.text)
        }))
        alert.addAction(UIAlertAction(title: cancelTitle, style: .cancel, handler: nil))
        self.present(alert, animated: true)
    }
    
    func startRename(source: FileEntry, newName: String, panes: [CommanderPane]) {
        let url = source.url
        let newUrl = url.deletingLastPathComponent().appendingPathComponent(newName)
#if targetEnvironment(macCatalyst)
        guard allowTransferPaths(writing: [url, newUrl]) else { return }
        let renameQueue = transferQueue
#endif
        guard url.path != newUrl.path else {
            updateGlobalStatus(L10n.get("ready"))
            return
        }
        
        showProgress(L10n.get("rename_title"), progress: 0, cancellable: true, indeterminate: true)
        DispatchQueue.global(qos: .userInitiated).async {
#if targetEnvironment(macCatalyst)
            var sourceInfo = stat()
            let identity = lstat(url.path, &sourceInfo) == 0 ? SelectedFileIdentity(sourceInfo) : nil
#endif
            do {
                try SafeFileOperations.renameEntry(url, to: newUrl, checkCancellation: self.operationCancellation.check)
                let record = FileUndoRecord(source: url, destination: newUrl, replacedBackup: nil,
                    iCloudDirectoryRename: SafeFileOperations.isICloudDirectory(newUrl))
                DispatchQueue.main.async {
                    self.operationHistory.append(.rename(record: record))
                    self.refreshAllPanes(clearSelectionIn: panes)
                    self.finishProgress(String(format: L10n.get("renamed_item"), newName))
                }
            } catch {
#if targetEnvironment(macCatalyst)
                if SafeFileOperations.isExclusiveRenameUnsupported(error), let renameQueue, let identity,
                   SafeFileOperations.distinctNamesInSameDirectory(url, newUrl) {
                    let parent = url.deletingLastPathComponent()
                    do {
                        // If the mount has no exclusive rename, publish through
                        // the transfer journal instead of overwriting a public name.
                        let directory = try DurableTransferQueue.DestinationDirectory(
                            at: parent.resolvingSymlinksInPath())
                        guard directory.supportsQueuedRename,
                              NASExclusiveCopy.isFSKitNTFS(parent) || NASExclusiveCopy.isSMB(parent) else { throw error }
                        try self.operationCancellation.check()
                        try identity.verify(at: url)
                        renameQueue.enqueue(source: url, destination: newUrl, move: true, renamesEntry: true,
                                            selectedSource: identity, preparedDirectory: directory)
                        DispatchQueue.main.async {
                            self.showTransferQueue()
                            self.finishProgress(L10n.get("transfer_queued"))
                        }
                        return
                    } catch {
                        DispatchQueue.main.async { self.finishProgress(HistoryFailure.presentation(error)) }
                        return
                    }
                }
#endif
                DispatchQueue.main.async {
                    self.finishProgress(HistoryFailure.presentation(error))
                }
            }
        }
    }

    func isValidFileName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains(":") && !name.contains("\0")
    }
}
