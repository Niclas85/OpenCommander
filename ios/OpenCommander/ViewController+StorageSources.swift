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

extension ViewController: UIDocumentInteractionControllerDelegate {
    func documentInteractionControllerViewControllerForPreview(_ controller: UIDocumentInteractionController) -> UIViewController {
        self
    }
}

extension ViewController: QLPreviewControllerDataSource {
    func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
        documentPreviewURLs.count
    }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        documentPreviewURLs[index] as NSURL
    }
}

// MARK: - Desktop file access and keyboard workflow

extension ViewController {
    @objc func showComputerLocations() {
#if targetEnvironment(macCatalyst)
        let alert = UIAlertController(title: L10n.get("computer_locations"), message: nil, preferredStyle: .actionSheet)
        var locations: [(String, URL)] = [
            (L10n.get("computer_root"), URL(fileURLWithPath: "/", isDirectory: true)),
            (L10n.get("home_folder"), HostFileSystem.homeDirectory)
        ]
        locations.append((L10n.get("downloads_folder"), HostFileSystem.downloadsDirectory))
        locations.append((L10n.get("desktop_folder"), HostFileSystem.desktopDirectory))
        for location in HostFileSystem.availableStorageLocations() {
            let prefix: String
            switch location.kind {
            case .externalDrive: prefix = L10n.get("external_drive")
            case .networkShare: prefix = L10n.get("network_share")
            case .cloudStorage: prefix = L10n.get("cloud_storage")
            }
            let name = location.isLocalArchive ? "\(location.name) — \(L10n.get("cloud_local_archive"))" : location.name
            locations.append(("\(prefix): \(name)", location.url))
        }
        var addedPaths = Set<String>()
        for (title, url) in locations where addedPaths.insert(url.standardizedFileURL.path).inserted {
            alert.addAction(UIAlertAction(title: title, style: .default) { _ in
                self.openLocation(url, in: self.activePane ?? self.leftPane)
            })
        }
        let fullDiskTitle = fullDiskAccessStatus == .granted
            ? L10n.get("full_disk_access_active")
            : L10n.get("full_disk_access")
        alert.addAction(UIAlertAction(title: fullDiskTitle, style: .default) { _ in
            if self.fullDiskAccessStatus == .granted {
                self.refreshFullDiskAccessStatus(showFeedback: true)
            } else {
                self.showFullDiskAccessOnboarding()
            }
        })
        let ntfsAction = hasBundledNTFSWriteSupport ? "ntfs_automatic_write_settings" : "ntfs_extension_settings"
        alert.addAction(UIAlertAction(title: L10n.get(ntfsAction), style: .default) { _ in
            self.showNTFSExtensionOnboarding()
        })
        alert.addAction(UIAlertAction(title: L10n.get("connect_to_server"), style: .default) { _ in
            self.showConnectToServerDialog()
        })
        alert.addAction(UIAlertAction(title: L10n.get("choose_other_folder"), style: .default) { _ in
            self.presentFolderPicker()
        })
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = openFolderButton ?? view
            popover.sourceRect = (openFolderButton ?? view).bounds
        }
        present(alert, animated: true)
#else
        presentStorageSources()
#endif
    }

#if !targetEnvironment(macCatalyst)
    func openMobileSource(_ source: StorageSourcesController.Source) {
        guard presentedViewController == nil, !operationInProgress else { return }
        if source == .files {
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: false)
            picker.delegate = self
            picker.shouldShowFileExtensions = true
            singleFilePicker = picker
            present(picker, animated: true)
            return
        }
        guard let library = source.makeLibrary() else { return }
        let done = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        done.accessibilityIdentifier = "MobileLibraryClose"
        library.navigationItem.leftBarButtonItem = done
        presentMobileStorage(library)
    }

    func presentMobileStorage(_ controller: UIViewController) {
        let navigation = UINavigationController(rootViewController: controller)
        navigation.modalPresentationStyle = .fullScreen
        navigation.overrideUserInterfaceStyle = view.overrideUserInterfaceStyle
        present(navigation, animated: true)
    }

    func openPickedMobileFile(_ url: URL, from picker: UIDocumentPickerViewController) {
        let scoped = url.startAccessingSecurityScopedResource()
        let access = PreviewDownloadLifetime { if scoped { url.stopAccessingSecurityScopedResource() } }
        let open = { [weak self] in
            guard let self else { return }
            self.previewFile(FileEntry(url: url, parent: nil, knownDirectory: false), releaseDownload: { _ = access },
                             openExternally: { [weak self] in
                guard let self, self.presentedViewController == nil else { return }
                let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                share.completionWithItemsHandler = { _, _, _, _ in _ = access }
                share.popoverPresentationController?.sourceView = self.view
                share.popoverPresentationController?.sourceRect = CGRect(origin: self.view.center, size: .zero)
                self.present(share, animated: true)
            })
        }
        if presentedViewController === picker {
            picker.dismiss(animated: true, completion: open)
        } else {
            open()
        }
    }

    func retainMobileFolderAccess(_ url: URL) {
        guard !securityScopedURLs.contains(url), url.startAccessingSecurityScopedResource() else { return }
        securityScopedURLs.append(url)
    }

    func presentStorageSources() {
        guard presentedViewController == nil, !operationInProgress else { return }
        let sources = StorageSourcesController(style: .insetGrouped)
        sources.chooseFile = { [weak self] in self?.openMobileSource(.files) }
        sources.chooseFolder = { [weak self] in self?.presentFolderPicker() }
        sources.localFiles = { [weak self] in
            guard let self else { return }
            let pane = self.activePane ?? self.leftPane!
            self.clearStoredFolderLocation(forPane: pane.title)
            self.openLocation(self.mobileDocumentsURL, in: pane, persistPath: false)
        }
        sources.importedFiles = { [weak self] in self?.openLocalMediaFolder() }
        sources.downloads = { [weak self] in
            guard let self else { return }
            let downloads = SharedDownloads.downloads(in: self.mobileDocumentsURL)
            do {
                try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
                self.openLocation(downloads, in: self.activePane ?? self.leftPane, persistPath: false)
            } catch {
                self.updateGlobalStatus(L10n.get("history_error_generic"))
            }
        }
        sources.importMedia = { [weak self] in self?.presentPhotoVideoPicker() }
        let stored = UserDefaults.commander.dictionary(forKey: "media_connected_folders") as? [String: Data] ?? [:]
        let localDocuments = mobileDocumentsURL.standardizedFileURL.resolvingSymlinksInPath()
        var saved: [String: Data] = [:]
        for (path, data) in stored {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, options: .withoutImplicitStartAccessing,
                                  relativeTo: nil, bookmarkDataIsStale: &stale) {
                let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
                if canonical != localDocuments { saved[canonical.path] = data }
            } else {
                // Preserve offline provider connections so the user can reconnect.
                saved[path] = data
            }
        }
        for pane in [leftPane, rightPane].compactMap({ $0 }) {
            guard let data = UserDefaults.commander.data(forKey: bookmarkKey(forPane: pane.title)) else { continue }
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: .withoutImplicitStartAccessing,
                                     relativeTo: nil, bookmarkDataIsStale: &stale) else { continue }
            let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
            if canonical != localDocuments, saved[canonical.path] == nil { saved[canonical.path] = data }
        }
        UserDefaults.commander.set(saved, forKey: "media_connected_folders")
        for (path, data) in saved.sorted(by: { $0.key.localizedStandardCompare($1.key) == .orderedAscending }) {
            sources.locations.append(.init(title: URL(fileURLWithPath: path).lastPathComponent, open: { [weak self] in
                guard let self else { return }
                do {
                    var stale = false
                    let url = try URL(resolvingBookmarkData: data, options: .withoutImplicitStartAccessing,
                                      relativeTo: nil, bookmarkDataIsStale: &stale)
                    self.retainMobileFolderAccess(url)
                    var bookmark = data
                    if stale, let renewed = try? url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil) {
                        bookmark = renewed
                        var folders = UserDefaults.commander.dictionary(forKey: "media_connected_folders") as? [String: Data] ?? [:]
                        folders[path] = renewed
                        UserDefaults.commander.set(folders, forKey: "media_connected_folders")
                    }
                    let pane = self.activePane ?? self.leftPane!
                    UserDefaults.commander.set(bookmark, forKey: self.bookmarkKey(forPane: pane.title))
                    self.openLocation(url, in: pane, persistPath: false)
                } catch { self.showFolderAccessFailure(error) }
            }, forget: { [weak self] in
                guard let self else { return }
                var folders = UserDefaults.commander.dictionary(forKey: "media_connected_folders") as? [String: Data] ?? [:]
                folders.removeValue(forKey: path)
                UserDefaults.commander.set(folders, forKey: "media_connected_folders")
                for title in ["1", "2"] {
                    guard let bookmark = UserDefaults.commander.data(forKey: self.bookmarkKey(forPane: title)) else { continue }
                    var stale = false
                    let url = try? URL(resolvingBookmarkData: bookmark, options: .withoutImplicitStartAccessing,
                                       relativeTo: nil, bookmarkDataIsStale: &stale)
                    if bookmark == data || url?.standardizedFileURL.resolvingSymlinksInPath().path == path {
                        self.clearStoredFolderLocation(forPane: title)
                    }
                }
            }))
        }
        presentMobileStorage(sources)
    }

    func localMediaFolderURL() throws -> URL {
        let media = mobileDocumentsURL.appendingPathComponent("Media", isDirectory: true)
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        return media
    }

    func openLocalMediaFolder() {
        do {
            let media = try localMediaFolderURL()
            openLocation(media, in: activePane ?? leftPane, persistPath: false)
        } catch {
            updateGlobalStatus(String(format: L10n.get("error_prefix"), error.localizedDescription))
        }
    }

    func presentPhotoVideoPicker() {
        guard !mediaImportInProgress else {
            updateGlobalStatus(L10n.get("drop_busy"))
            return
        }
        mediaImportPane = activePane ?? leftPane
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .any(of: [.images, .videos])
        configuration.selectionLimit = 0
        configuration.selection = .ordered
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        picker.modalPresentationStyle = .fullScreen
        present(picker, animated: true)
    }

    func presentMusicPicker() {
        let picker = MPMediaPickerController(mediaTypes: .music)
        picker.delegate = self
        picker.allowsPickingMultipleItems = true
        picker.showsCloudItems = true
        picker.prompt = L10n.get("music_picker_prompt")
        present(picker, animated: true)
    }
#endif

}
