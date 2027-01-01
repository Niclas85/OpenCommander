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
#if targetEnvironment(macCatalyst)
    @objc func showLocationSettings() {
        presentLocationSettings(focusing: nil)
    }

    func editLocationFromBar(_ path: String) {
        if settingsPanel == nil, let cloud = CloudConnection.load().first(where: { $0.locationPath == path }) {
            editCloudConnection(cloud)
        } else {
            presentLocationSettings(focusing: path)
        }
    }

    func presentLocationSettings(focusing path: String?, editing remote: RemoteConnection? = nil) {
        if let settingsPanel {
            view.bringSubviewToFront(settingsPanel.view)
            if let settings = settingsPanel.topViewController as? DesktopLocationSettingsViewController {
                if let path { settings.focusLocation(path) }
                if let remote { settings.editRemote(remote) }
            }
            return
        }
        guard !settingsDiscoveryPending, presentedViewController == nil, let bridge = DesktopBridge.shared else { return }
        settingsDiscoveryPending = true
        // Use the same discovery snapshot as the locations bar. A second
        // probe can stall opening Settings on a busy or unreachable volume.
        let locations = lastDiscoveredLocations
        DispatchQueue.global(qos: .utility).async {
            var entries = DesktopLocationPreferences.load()
            var details: [String: String] = [:]
            let builtins = [(L10n.get("mac_location"), URL(fileURLWithPath: "/", isDirectory: true)),
                (L10n.get("home_folder"), HostFileSystem.homeDirectory),
                (L10n.get("downloads_folder"), HostFileSystem.downloadsDirectory),
                (L10n.get("location_desktop"), HostFileSystem.desktopDirectory),
                (L10n.get("location_documents"), HostFileSystem.homeDirectory.appendingPathComponent("Documents", isDirectory: true))]
            let discoveredByPath = Dictionary(locations.map { ($0.preferencePath, $0) }, uniquingKeysWith: { first, _ in first })
            let googleArchives = discoveredByPath.filter { _, location in
                location.isLocalArchive && location.syncProvider == "drive" &&
                    HostFileSystem.isRemovableGoogleDriveArchive(location.url)
            }.compactMapValues { try? DurableTransferQueue.DeletionIdentity.read($0.url) }
            let syncProviders = discoveredByPath.compactMapValues { $0.syncManagementApplication }
            let choices = builtins.map { ($0.0, $0.1, $0.1.resolvingSymlinksInPath().standardizedFileURL.path) } +
                locations.map { ($0.displayName, $0.url, $0.preferencePath) }
            for (name, url, path) in choices {
                let discovered = discoveredByPath[path]
                details[path] = path
                if let discovered, !discovered.visibleByDefault {
                    details[path] = "\(discovered.displayName)\n\(path)"
                }
                if !entries.contains(where: { $0.path == path }) {
                    entries.append(DesktopLocationPreference(path: path, name: name,
                        enabled: discovered?.visibleByDefault ?? true, custom: false))
                } else if let index = entries.firstIndex(where: { $0.path == path }), !entries[index].custom {
                    if discovered?.visibleByDefault == false && entries[index].visibilityConfigured != true {
                        entries[index].enabled = false
                    }
                    if entries[index].name == discovered?.name || discovered?.previousDefaultNames.contains(entries[index].name) == true ||
                        (url == HostFileSystem.homeDirectory && ["Home Folder", "Benutzerordner"].contains(entries[index].name)) {
                        entries[index].name = name
                    }
                }
            }
            let onlinePath = DesktopLocationPreferences.oneDriveOnlinePath
            if !entries.contains(where: { $0.path == onlinePath }) {
                entries.insert(DesktopLocationPreference(path: onlinePath, name: "OneDrive online", enabled: true, custom: false), at: 0)
            }
            details[onlinePath] = L10n.get("onedrive_online_location_help")
            let iPhonePath = DesktopLocationPreferences.connectedIPhonesPath
            if !entries.contains(where: { $0.path == iPhonePath }) {
                entries.insert(DesktopLocationPreference(path: iPhonePath, name: "iPhone", enabled: true, custom: false), at: 0)
            }
            details[iPhonePath] = L10n.get("iphone_location_help")
            for remote in RemoteConnection.load() { details[remote.locationPath] = remote.displayAddress }
            for cloud in CloudConnection.load() {
                details[cloud.locationPath] = cloud.readableSubtitle
                if !entries.contains(where: { $0.path == cloud.locationPath }) {
                    entries.append(DesktopLocationPreference(path: cloud.locationPath, name: cloud.name, enabled: true, custom: true))
                }
            }
            for entry in entries where !entry.custom && entry.path != onlinePath && details[entry.path] == nil {
                details[entry.path] = "\(L10n.get("location_disconnected"))\n\(entry.path)"
            }
            DispatchQueue.main.async {
                self.settingsDiscoveryPending = false
                guard self.presentedViewController == nil, self.settingsPanel == nil else { return }
                let settings = DesktopLocationSettingsViewController(entries: entries, changed: { [weak self] entries in
                    DesktopLocationPreferences.save(entries)
                    self?.reloadStorageLocationsBar()
                }, chooseFolder: { completion in
                    bridge.chooseLocation(title: L10n.get("location_add"), completion: completion)
                })
                settings.languageChanged = { [weak self] code in self?.applyLanguage(code) }
                settings.locationDetails = details
                settings.discoveredLocationPaths = Set(choices.map { $0.2 })
                settings.removableGoogleDriveArchives = Set(googleArchives.keys)
                settings.syncProviders = syncProviders
                settings.manageSyncProvider = { [weak self] provider in
                    if provider == "iCloud Drive" {
                        self?.openSystemSettings("x-apple.systempreferences:com.apple.preferences.AppleIDPrefPane", status: nil)
                    } else {
                        self?.openSyncApplication(named: provider)
                    }
                }
                settings.trashGoogleDriveArchive = { [weak self] path, completion in
                    guard let self, let identity = googleArchives[path] else { completion(false); return }
                    self.removeGoogleDriveArchive(path, expectedIdentity: identity, completion: completion)
                }
                settings.darkMode = self.darkMode
                settings.overrideUserInterfaceStyle = self.darkMode ? .dark : .light
                settings.themeChanged = { [weak self] in self?.toggleDarkModeFromTap() }
                settings.defaultAppRequested = { [weak self] in self?.showFolderDefaultPreferences() }
                settings.legalRequested = { [weak self] in self?.showLegalDialog() }
                settings.oneDriveRequested = { [weak self] in self?.openOneDriveOnline(signIn: true) }
                settings.cloudRequested = { [weak self] profile, customClient in
                    self?.editCloudConnection(profile, customClient: customClient)
                }
                settings.cloudRepairRequested = { [weak self] in self?.showCloudRepairActions($0) }
                settings.cloudDisconnectRequested = { [weak self] in self?.disconnectCloudConnection($0) ?? false }
                settings.remoteDisconnectRequested = { [weak self] in self?.disconnectRemoteConnection($0) ?? false }
                settings.connectionsRequested = { [weak self] in self?.showConnections() }
                settings.cleanupRequested = { [weak self] in self?.showTrashPanel(cleanup: true) }
                settings.smbRequested = { [weak self] in self?.connectSMB($0) }
                settings.remoteEditAllowed = { [weak self] in self?.canChangeOnlineAccount(for: "remote:" + $0.id) == true }
                settings.remoteChanged = { [weak self] in
                    self?.closePanes(using: $0.locationPath)
                    self?.updateDesktopActions()
                }
                let navigation = UINavigationController(rootViewController: settings)
                navigation.overrideUserInterfaceStyle = self.darkMode ? .dark : .light
                settings.closeRequested = { [weak self] action in
                    guard let self, let panel = self.settingsPanel else { return }
                    panel.willMove(toParent: nil)
                    panel.view.removeFromSuperview()
                    panel.removeFromParent()
                    self.settingsPanel = nil
                    self.applyDeferredAppearanceIfReady()
                    self.activePane?.focusDisplayedFileList()
                    action?()
                }
                self.settingsPanel = navigation
                self.addChild(navigation)
                navigation.view.translatesAutoresizingMaskIntoConstraints = false
                navigation.view.accessibilityIdentifier = "NonModalSettingsPanel"
                navigation.view.layer.cornerRadius = 12
                navigation.view.clipsToBounds = true
                self.view.addSubview(navigation.view)
                NSLayoutConstraint.activate([
                    navigation.view.trailingAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
                    navigation.view.topAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.topAnchor, constant: 72),
                    navigation.view.bottomAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.bottomAnchor, constant: -64),
                    navigation.view.widthAnchor.constraint(equalTo: self.view.widthAnchor, multiplier: 0.48)])
                navigation.didMove(toParent: self)
                settings.becomeFirstResponder()
                if let path {
                    self.view.layoutIfNeeded()
                    settings.focusLocation(path)
                }
                if let remote { settings.editRemote(remote) }
            }
        }
    }

    func removeGoogleDriveArchive(_ path: String, expectedIdentity: DurableTransferQueue.DeletionIdentity,
                                          completion: @escaping (Bool) -> Void) {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        DispatchQueue.global(qos: .utility).async {
            let valid = HostFileSystem.isRemovableGoogleDriveArchive(url) &&
                (try? DurableTransferQueue.DeletionIdentity.read(url)) == expectedIdentity
            DispatchQueue.main.async { [weak self] in
                guard let self else { completion(false); return }
                guard valid else {
                    self.updateGlobalStatus(L10n.get("cannot_move_to_trash", url.lastPathComponent))
                    completion(false)
                    return
                }
                let entry = FileEntry(url: url, parent: nil, knownDirectory: true)
                self.enqueueDesktopDeletion(sources: [entry], toTrash: true, expectedIdentity: expectedIdentity,
                                            forgetLocationAfterDeletion: true, completion: completion)
            }
        }
    }

    func forgetTrashedArchiveLocation(_ path: String) {
        let entries = DesktopLocationPreferences.load()
        let remaining = entries.filter { $0.path != path }
        if entries.count != remaining.count { DesktopLocationPreferences.save(remaining) }
        lastDiscoveredLocations.removeAll { $0.preferencePath == path }
        (settingsPanel?.topViewController as? DesktopLocationSettingsViewController)?.archiveWasRemoved(path)
        reloadStorageLocationsBar()
    }

    func applyDeferredAppearanceIfReady() {
        guard !operationInProgress, settingsPanel == nil, helpPanel == nil, cloudWizard == nil, let status = deferredAppearanceStatus else { return }
        deferredAppearanceStatus = nil
        rebuildApp(status: status)
    }

    @objc func focusTransferQueue() {
        showTransferQueue()
        transferPanel?.focusKeyboard()
    }

    @objc func toggleTransferQueue() {
        if transferPanel == nil {
            focusTransferQueue()
        } else {
            closeTransferQueue()
        }
    }

    func closeTransferQueue() {
        guard let panel = transferPanel else { return }
        panel.suspendUpdates()
        panel.willMove(toParent: nil)
        panel.view.removeFromSuperview()
        panel.removeFromParent()
        transferPanel = nil
        closedTransferPanel = panel
        transferDock?.isHidden = true
        activePane?.focusDisplayedFileList()
    }

    @objc func showTransferQueue() {
        guard transferPanel == nil else { return }
        guard let transferQueue, let dock = transferDock else { return }
        let panel: TransferQueuePanel
        if let cached = closedTransferPanel, cached.uses(transferQueue, cloudQueue: cloudTransferQueue,
                                                        cloudStoreUnavailable: cloudTransferStoreUnavailable) {
            panel = cached
        } else {
            panel = TransferQueuePanel(queue: transferQueue, cloudQueue: cloudTransferQueue,
                cloudStoreUnavailable: cloudTransferStoreUnavailable)
        }
        closedTransferPanel = nil
        panel.operationError = { [weak self] key in self?.updateGlobalStatus(L10n.get(key)) }
        panel.canRetryHistorySave = { [weak self] in self?.canRetryTransferHistory == true }
        panel.retryHistorySave = { [weak self] in
            guard let self, self.canRetryTransferHistory else { return }
            self.transferQueue?.refresh()
            self.cloudTransferSession?.finalizeCompletions()
        }
        panel.openDestinationRequested = { [weak self] url in
            guard let self else { return }
            self.openLocation(url, in: self.activePane ?? self.leftPane, openContainingFolderIfNeeded: true)
        }
        transferPanel = panel
        addChild(panel); panel.view.translatesAutoresizingMaskIntoConstraints = false
        dock.isHidden = false; dock.addSubview(panel.view)
        NSLayoutConstraint.activate([
            panel.view.leadingAnchor.constraint(equalTo: dock.leadingAnchor),
            panel.view.trailingAnchor.constraint(equalTo: dock.trailingAnchor),
            panel.view.topAnchor.constraint(equalTo: dock.topAnchor),
            panel.view.bottomAnchor.constraint(equalTo: dock.bottomAnchor)])
        let preferred = UserDefaults.commander.double(forKey: "transferPanelHeight")
        resizeTransferPanel(preferred > 0 ? CGFloat(preferred) : defaultTransferHeight, persist: false)
        panel.heightRequested = { [weak self] height, persist in self?.resizeTransferPanel(height, persist: persist) }
        panel.didMove(toParent: self)
        panel.closeRequested = { [weak self] in self?.closeTransferQueue() }
        panel.render(transferJobs, limit: transferParallelism, error: transferStoreError, initialCloudJobs: cloudTransferJobs)
    }
    private var canRetryTransferHistory: Bool {
        guard durableHistory?.unavailable == false else { return false }
        return transferJobs.contains { $0.state == .completed && $0.historyCommitted != true } ||
            cloudTransferJobs.contains { $0.state == .completed && $0.historyCommitted != true }
    }
#if DEBUG
    /// Visible acceptance of the real common panel/schedulers, without any
    /// personal account or transport. Never enabled in a production bundle.
    var transferCardFixtureRoot: URL? {
        guard CommanderRuntimeHooks.isMacUITestHost,
              let root = AppDelegate.macUITestRoot,
              root.path.hasPrefix("/private/tmp/OpenCommander-MacUITest-"),
              UUID(uuidString: String(root.lastPathComponent.dropFirst("OpenCommander-MacUITest-".count))) != nil else { return nil }
        let marker = root.appendingPathComponent("CloudCardsFixture.txt")
        guard let attributes = try? marker.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              attributes.isRegularFile == true, attributes.isSymbolicLink != true, (attributes.fileSize ?? 100) <= 64,
              (try? String(contentsOf: marker, encoding: .utf8)) == "owned-queue-fixture-v1\n" else { return nil }
        return root
    }
    func installTransferCardFixture() {
        guard let root = transferCardFixtureRoot, let coordinator = cardFixtureCoordinator else { return }
        let endpoint = "fixture:" + root.lastPathComponent, path = root.appendingPathComponent("CloudCards")
        let existed = FileManager.default.fileExists(atPath: path.appendingPathComponent("queue-v1.json").path)
        do {
            let cloud = try CloudTransferQueue(directory: path, coordinator: coordinator, validateBindings: { bindings in
                guard !bindings.isEmpty, bindings.allSatisfy({ $0.endpoint == endpoint && $0.account == "owned-ui-fixture" }) else { throw CloudConnection.failure("cloud_undo_account") }
            }, execute: { request, progress in
                guard request.source.hasPrefix("Synthetic cloud:/"), request.destination.hasPrefix("Synthetic cloud:/"),
                      request.local.isEmpty else { throw CloudConnection.failure("cloud_invalid") }
                var bytes: Int64 = 0
                while FileManager.default.fileExists(atPath: root.appendingPathComponent("HoldCloudCards.txt").path) {
                    try Task.checkCancellation(); bytes += 1
                    progress(.init(phase: .uploading, bytes: bytes, total: nil))
                    try await Task.sleep(nanoseconds: 200_000_000)
                }
                try Task.checkCancellation()
                return .init(operations: [.cloud(record: .init(action: L10n.get("copy"), source: request.source,
                    destination: request.destination, actionKey: "copy"))])
            })
            cloudTransferQueue = cloud
            cloud.changed = { [weak self, weak cloud] jobs, _, failed in
                guard let self, let cloud else { return }
                self.cloudTransferJobs = jobs; self.transferPanel?.renderCloud(jobs)
                if failed { self.updateGlobalStatus(L10n.get("transfer_store_error")) }
                for job in jobs where job.state == .completed && job.historyCommitted != true {
                    do {
                        guard let result = try cloud.result(job.id) else { continue }
                        try self.acceptCloudTransferHistory(job.id, operations: result.operations)
                        try cloud.acknowledgeHistory(job.id)
                    } catch { self.updateGlobalStatus(L10n.get("history_store_error")) }
                }
            }
            if !existed {
                for index in 1...3 {
                    let name = "Fixture cloud \(index).txt"
                    _ = try cloud.enqueue(.init(kind: .upload, checkpoint: UUID(),
                        bindings: [.init(endpoint: endpoint, account: "owned-ui-fixture")],
                        source: "Synthetic cloud:/" + name, destination: "Synthetic cloud:/Target/" + name,
                        remote: [.init(namespace: endpoint, components: [name], writing: true)], local: []))
                }
            }
            cloudTransferJobs = cloud.snapshot()
            DispatchQueue.main.async { [weak self] in self?.showTransferQueue() }
        } catch { updateGlobalStatus(L10n.get("transfer_store_error")) }
    }
#endif
    func resizeTransferPanel(_ requested: CGFloat, persist: Bool) {
        guard requested.isFinite, let transferHeight, let transferDock else { return }
        transferHeight.constant = max(minimumTransferHeight, min(requested, view.bounds.height))
        view.layoutIfNeeded()
        if persist { UserDefaults.commander.set(Double(transferDock.bounds.height), forKey: "transferPanelHeight") }
    }

    struct PreparedDurableCopy {
        let parent: URL
        let directory: DurableTransferQueue.DestinationDirectory
        let sources: [URL]
        let identities: [SelectedFileIdentity?]
    }

    nonisolated static func prepareDurableCopy(_ sources: [URL], to target: URL, move: Bool,
                                                       dropItems: [String: FileDropBatch.Item]?,
                                                       queue: DurableTransferQueue,
                                                       checkCancellation: () throws -> Void) throws -> PreparedDurableCopy? {
        var targetVolume = statfs()
        // The macOS WebDAV driver does not support the exclusive rename used
        // to publish durable copies. Use the existing staged foreground path.
        if statfs(target.path, &targetVolume) == 0, withUnsafeBytes(of: targetVolume.f_fstypename, {
            $0.prefix { $0 != 0 }.elementsEqual("webdav".utf8)
        }) { return nil }
        let synced = HostFileSystem.isCloudStorage(target)
        guard !synced || queue.supportsSyncedDestination(target) else { return nil }
        var resolved: [URL] = []
        var types: [FileAttributeType] = []
        for original in sources {
            try checkCancellation()
            guard let type = try? FileManager.default.attributesOfItem(atPath: original.path)[.type] as? FileAttributeType,
                  [.typeRegular, .typeDirectory, .typeSymbolicLink].contains(type) else { return nil }
            if synced || (move && HostFileSystem.isCloudStorage(original)) {
                guard type == .typeRegular && SafeFileOperations.providerLocation(original) else { return nil }
            }
            guard let base = canonicalTransferPath(original.deletingLastPathComponent()) else { return nil }
            resolved.append(base.appendingNativePath(original.lastPathComponent))
            types.append(type)
        }
        try checkCancellation()
        guard let parent = canonicalTransferPath(target) else {
            throw FileDropTransfer.error(L10n.get("drop_destination_changed"))
        }
        let directory = try DurableTransferQueue.DestinationDirectory(at: parent)
        var identities: [SelectedFileIdentity?] = []
        for (index, source) in resolved.enumerated() {
            try checkCancellation()
            let original = sources[index]
            let droppedIdentity = dropItems?[original.path]?.originalIdentity
            if dropItems != nil, droppedIdentity?.matches(source) != true {
                throw FileDropTransfer.error(L10n.get("remote_changed"))
            }
            let identity: SelectedFileIdentity?
            if let droppedIdentity {
                identity = droppedIdentity
            } else if HostFileSystem.isCloudStorage(original) {
                // The provider engine binds materialized data to its own proof.
                identity = nil
            } else {
                identity = try SelectedFileIdentity(at: source)
            }
            let ntfs = identity != nil && NASExclusiveCopy.ntfsMountRoot(at: source.deletingLastPathComponent()) != nil
            identities.append(ntfs ? identity?.bindingNTFSVolume(at: source) : identity)
            let preferred = parent.appendingNativePath(source.lastPathComponent)
            if source == preferred || (types[index] == .typeDirectory &&
                (parent.path == source.path || parent.path.hasPrefix(source.path + "/"))) {
                throw FileDropTransfer.error(String(format: L10n.get("cannot_copy_into_self"), source.lastPathComponent))
            }
        }
        return .init(parent: parent, directory: directory, sources: resolved, identities: identities)
    }

    nonisolated static func canonicalTransferPath(_ url: URL) -> URL? {
        guard let value = realpath(url.path, nil) else { return nil }
        defer { free(value) }
        return .nativeFileURL(String(cString: value), isDirectory: true)
    }

    func focusExistingDurableTransfer(_ id: UUID) {
        showTransferQueue()
        transferPanel?.focusLocalJob(id)
        if let error = transferStoreError { updateGlobalStatus(L10n.get(error)) }
        else if let job = transferJobs.first(where: { $0.id == id }) { updateGlobalStatus(L10n.get(job.statusKey)) }
    }

    func enqueuePreparedCopies(_ prepared: PreparedDurableCopy, binding: FileDropDestination,
                                       destinationChanged: String, queue: DurableTransferQueue,
                                       move: Bool, replace: Bool, completion: @escaping (Bool) -> Void) {
        if let error = transferStoreError {
            showTransferQueue()
            updateGlobalStatus(L10n.get(error))
            completion(false)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            guard binding.isCurrent else {
                DispatchQueue.main.async {
                    self.updateGlobalStatus(L10n.get(destinationChanged))
                    completion(false)
                }
                return
            }
            for (source, identity) in zip(prepared.sources, prepared.identities) {
                queue.enqueue(source: source, destination: prepared.parent.appendingNativePath(source.lastPathComponent),
                    move: move, replace: replace, resumeMatchingIntent: true, selectedSource: identity,
                    preparedDirectory: prepared.directory, existingSelected: { [weak self] id in
                        self?.focusExistingDurableTransfer(id)
                    })
            }
            DispatchQueue.main.async {
                self.showTransferQueue()
                self.updateGlobalStatus(L10n.get("transfer_queued"))
                completion(true)
            }
        }
    }
    func allowTransferPaths(reading: [URL] = [], writing: [URL] = []) -> Bool {
        guard transferQueue?.conflicts(reading: reading, writing: writing) != true,
              cloudTransferQueue?.conflictsLocal(reading: reading, writing: writing) != true else {
            updateGlobalStatus(L10n.get("transfer_paths_busy")); return false
        }
        return true
    }
    func allowTransferPaths(_ reservation: CommanderLocalReservation) -> Bool {
        guard transferQueue?.conflicts(with: reservation) != true,
              cloudTransferQueue?.conflictsLocal(with: reservation) != true else {
            updateGlobalStatus(L10n.get("transfer_paths_busy")); return false
        }
        return true
    }

    func showTransferCompletion(remaining: Int, externalSynchronizationUnverified: Bool) {
        let queueStatus = "\(L10n.get("transfer_queue")): \(remaining)"
        if externalSynchronizationUnverified {
            let notice = L10n.get("transfer_external_sync_unverified")
            updateGlobalStatus(remaining == 0 ? notice : "\(notice) · \(queueStatus)")
        } else {
            updateGlobalStatus(remaining == 0 ? L10n.get("transfer_completed") : queueStatus)
        }
    }

    func installCloudTransferSession(_ coordinator: CommanderTransferCoordinator) {
        do {
            let factory = CommanderTransferClientFactory()
            let checkpoints = CloudTransferCheckpoints(client: factory.client, reservation: factory.storageReservations)
            let session = try CommanderCloudTransferSession(directory: desktopDataDirectory.appendingPathComponent("CloudTransfers"),
                checkpoints: checkpoints, coordinator: coordinator,
                peerConflict: { [weak self] _ in self?.operationInProgress != false },
                history: { [weak self] id, records in
                    guard let self else { throw CommanderHistoryStore.Failure.unavailable }
                    try self.acceptCloudTransferHistory(id, operations: records)
                })
            cloudTransferSession = session; cloudTransferQueue = session.queue
            session.changed = { [weak self] jobs, _, failed in
                guard let self else { return }
                let before = self.cloudTransferJobs
                self.cloudTransferJobs = jobs; self.transferPanel?.renderCloud(jobs)
                if failed {
                    let key = self.cloudTransferQueue?.storeSpaceRetryable == true ? "transfer_store_space" : "transfer_store_error"
                    self.updateGlobalStatus(L10n.get(key))
                } else if self.transferStoreError == nil && self.globalStatus.text == L10n.get("transfer_store_space") {
                    self.updateGlobalStatus(L10n.get("transfer_queue"))
                }
                let recordedIDs = Set(before.filter { $0.historyCommitted == true }.map(\.id))
                let completed = jobs.filter { $0.state == .completed && $0.historyCommitted == true && !recordedIDs.contains($0.id) }
                if !completed.isEmpty || Set(before.map(\.id)) != Set(jobs.map(\.id)) { self.refreshAllPanes(clearSelectionIn: []) }
                if !completed.isEmpty && !self.operationInProgress && !failed {
                    let remaining = jobs.filter { ![.completed, .cancelled].contains($0.state) }.count
                    let externalSynchronizationUnverified = completed.contains { $0.progress.externalSynchronizationUnverified == true }
                    self.showTransferCompletion(remaining: remaining, externalSynchronizationUnverified: externalSynchronizationUnverified)
                }
            }
            session.completionFailed = { [weak self] _ in self?.updateGlobalStatus(L10n.get("history_store_error")) }
            cloudTransferJobs = session.queue.snapshot()
            session.refresh()
        } catch {
            cloudTransferStoreUnavailable = true
            DispatchQueue.main.async { [weak self] in self?.showCloudTransferStoreError() }
        }
    }
    func showCloudTransferStoreError() {
        showTransferQueue()
        if cloudTransferQueue?.storeSpaceRetryable == true {
            updateGlobalStatus(L10n.get("transfer_store_space"))
        } else {
            updateGlobalStatus(L10n.get("cloud_storage") + " · " + L10n.get("transfer_store_error"))
        }
    }
    func ownsCloudCheckpoint(_ id: UUID) -> Bool { cloudTransferStoreUnavailable || cloudTransferSession?.owns(id) == true }
    var canAdmitCloudTransfers: Bool { !cloudTransferStoreUnavailable && cloudTransferSession != nil && cloudTransferSession?.queue.storeFailed != true }
    @discardableResult func admitCloudCheckpoint(_ checkpoint: CloudTransferCheckpoints.Checkpoint, recovering: Bool = false) async throws -> UUID {
        guard !cloudTransferStoreUnavailable, let session = cloudTransferSession else {
            throw CloudTransferQueue.Failure.store
        }
        let id = try await session.admit(checkpoint, recovering: recovering)
        showTransferQueue()
        updateGlobalStatus(L10n.get("transfer_queued"))
        return id
    }
    /// Legacy browser mutations have no complete physical remote claim yet.
    /// They cannot run underneath a queued recovery worker or its held journal.
    func allowForegroundCloudMutation() -> Bool {
        if cloudTransferStoreUnavailable || cloudTransferQueue?.storeFailed == true {
            showCloudTransferStoreError()
            return false
        }
        guard cloudTransferSession?.blocksForegroundMutation != true else {
            updateGlobalStatus(L10n.get("transfer_paths_busy")); return false
        }
        return true
    }

    func recycleOneDriveItem(_ item: OneDriveItem, client: OneDriveClient) async throws {
        try await withOnlineWriteReservation(storage: { try await client.deletionStorage(item) }) { _ in
            try await client.recycle(item)
        }
    }

    func recycleCloudItem(_ item: OneDriveItem, client: CloudFileClient) async throws {
        if client.profile.kind == "pcloud" {
            try await withPCloudReservation { try await client.moveToProviderTrash(item) }
            return
        }
        try await withOnlineWriteReservation(storage: {
            // The provider can expose a Google document under an export
            // filename. Claim the verified parent before issuing the delete.
            let path = try client.persistentPath(item.parentReference?.id) ?? "/"
            guard path.hasPrefix("/") else { throw CloudConnection.failure("cloud_invalid") }
            return path == "/" ? try await client.storageRoot() : try await client.storageEntry(String(path.dropFirst()))
        }) { identity in
            try await client.moveToProviderTrash(item, expectedConfiguration: identity)
        }
    }

    private func withPCloudReservation(_ perform: () async throws -> Void) async throws {
        // The durable queue cannot admit pCloud endpoints: their storage
        // identity is unsupported. The browser serializes foreground pCloud
        // mutations. Local filesystem aliases still need coordination.
        guard !cloudTransferStoreUnavailable, cloudTransferQueue?.storeFailed != true else {
            showCloudTransferStoreError()
            throw CloudConnection.failure("transfer_paths_busy")
        }
        guard let transferCoordinator, let mounts = HostFileSystem.pCloudTrashMounts() else {
            guard allowForegroundCloudMutation() else { throw CloudConnection.failure("transfer_paths_busy") }
            try await perform()
            return
        }
        let key = CommanderTransferCoordinator.Key(owner: .cloud, id: UUID())
        let claim = CommanderTransferCoordinator.Claim(local: CommanderLocalReservation(writing: mounts),
            remote: [.init(namespace: "pcloud-foreground", components: [], writing: true)])
        guard transferCoordinator.acquire(key, claim: claim) else { throw CloudConnection.failure("transfer_paths_busy") }
        defer { transferCoordinator.release(key) }
        try await perform()
        return
    }

    // Claim the verified destination instead of blocking unrelated paused jobs.
    func withOnlineCreation(client: any CommanderOnlineClient, parent: String?, name: String,
                            perform: () async throws -> Void) async throws {
        guard client.validFileName(name) else { throw CloudConnection.failure("cloud_invalid") }
        if let cloud = client as? CloudFileClient, cloud.profile.kind == "pcloud" {
            try await withPCloudReservation(perform)
            return
        }
        guard client is OneDriveClient || client is CloudFileClient else {
            guard allowForegroundCloudMutation() else { throw CloudConnection.failure("transfer_paths_busy") }
            try await perform()
            return
        }
        // iCloud can prove only existing objects. Reserve the new child under
        // the verified directory while keeping the client's vacancy checks.
        if let cloud = client as? CloudFileClient, cloud.profile.kind == "iclouddrive" {
            try await withOnlineWriteReservation(relative: name, storage: {
                guard let path = try cloud.persistentPath(parent), path.hasPrefix("/") else {
                    throw CloudConnection.failure("cloud_invalid")
                }
                if path == "/" { return try await cloud.storageRoot() }
                let directory = try await cloud.storageEntry(String(path.dropFirst()))
                guard directory.entryIsDirectory == true, directory.directoryProviderID != nil else {
                    throw CloudConnection.failure("cloud_invalid_listing")
                }
                return directory
            }) { _ in try await perform() }
            return
        }
        try await withOnlineWriteReservation(storage: {
            if let native = client as? OneDriveClient {
                let path = try await native.canonicalPath(parent)
                return try await native.storageEntry(path == "/" ? name : String(path.dropFirst()) + "/" + name)
            }
            guard let cloud = client as? CloudFileClient, let path = try cloud.persistentPath(parent), path.hasPrefix("/") else {
                throw CloudConnection.failure("cloud_invalid")
            }
            return try await cloud.storageEntry(path == "/" ? name : String(path.dropFirst()) + "/" + name)
        }) { _ in try await perform() }
    }

    private func withOnlineWriteReservation(relative: String = "", storage: () async throws -> CloudStorageRoot,
                                            perform: (String?) async throws -> Void) async throws {
        guard !cloudTransferStoreUnavailable, cloudTransferQueue?.storeFailed != true else {
            showCloudTransferStoreError()
            throw CloudConnection.failure("transfer_paths_busy")
        }
        guard let transferCoordinator else {
            guard allowForegroundCloudMutation() else { throw CloudConnection.failure("transfer_paths_busy") }
            try await perform(nil)
            return
        }
        let storage = try await storage()
        let access = try storage.scopes(relative: relative).map {
            CommanderTransferCoordinator.Remote(namespace: $0.namespace, components: $0.components, writing: true)
        }
        let key = CommanderTransferCoordinator.Key(owner: .cloud, id: UUID())
        let claim = CommanderTransferCoordinator.Claim(local: CommanderLocalReservation(), remote: access)
        guard !cloudTransferStoreUnavailable, cloudTransferQueue?.storeFailed != true,
              transferCoordinator.acquire(key, claim: claim) else {
            throw CloudConnection.failure("transfer_paths_busy")
        }
        defer { transferCoordinator.release(key) }
        try await perform(storage.configurationIdentity)
    }

    func openSyncApplication(for url: URL) {
        guard let name = HostFileSystem.cloudClientName(for: url) else { return }
        openSyncApplication(named: name)
    }

    private func openSyncApplication(named name: String) {
        guard let bridge = DesktopBridge.shared,
              let application = bridge.installedCloudApplications().first(where: { $0["name"] == name }),
              let path = application["path"] else {
            updateGlobalStatus(L10n.get("location_sync_provider_missing", name))
            return
        }
        bridge.openFile(URL(fileURLWithPath: path), application: nil) { [weak self] opened, error in
            let status = opened ? L10n.get("cloud_client_opened") : L10n.get("location_sync_provider_missing", name)
            self?.updateGlobalStatus(error?.localizedDescription ?? status)
        }
    }

    func openOneDriveOnline(signIn: Bool = false) {
        if signIn, let pane = activePane ?? leftPane, !pane.isBrowsingOnlineArchive, let browser = pane.onlineBrowser,
           browser.locationPreferencePath == DesktopLocationPreferences.oneDriveOnlinePath {
            browser.connect()
            return
        }
        openOnlineBrowser(remote: nil, signIn: signIn)
    }
    func canChangeOnlineAccount(for endpoint: String) -> Bool {
        cloudTransferQueue?.snapshot().contains { job in
            job.state == .running && job.request.bindings.contains { $0.endpoint == endpoint }
        } != true
    }
    func openRemoteConnection(_ remote: RemoteConnection) {
        openOnlineBrowser(remote: remote)
    }
    func openCloudConnection(_ cloud: CloudConnection) { openOnlineBrowser(remote: nil, cloud: cloud) }

    func closeOnlineArchiveSnapshots() {
        for pane in [leftPane, rightPane] { pane?.currentDirectory?.onlineArchive?.removeDownload() }
    }
    func requestCloudBindingConfirmation(_ profile: CloudConnection) {
        guard !operationInProgress, cloudSetupTask == nil, presentedViewController == nil,
              let bridge = DesktopBridge.shared, CloudConnection.load().contains(profile) else { return }
        showProgress(L10n.get("cloud_connecting"), progress: 0, cancellable: false, indeterminate: true)
        cloudSetupTask = Task { [weak self] in
            guard let self else { return }
            defer { self.cloudSetupTask = nil }
            do {
                let connection = try JSONEncoder().encode(profile)
                let preview: Data = try await withCheckedThrowingContinuation { continuation in
                    bridge.previewCloudBinding(connection) { data, error in
                        if let error { continuation.resume(throwing: error) }
                        else if let data { continuation.resume(returning: data) }
                        else { continuation.resume(throwing: CloudConnection.failure("cloud_config_changed")) }
                    }
                }
                self.finishProgress(profile.name)
                guard self.presentedViewController == nil else { return }
                self.showScrollableDialog(title: L10n.get("cloud_binding_reconfirm"),
                    message: profile.name + "\n\n" + L10n.get("cloud_binding_explanation"),
                    actionTitle: L10n.get("cloud_binding_reconfirm"), actionIdentifier: "CloudConfirmBindingAction",
                    dismissTitle: L10n.get("cancel"), action: { [weak self] in self?.confirmCloudBinding(profile, preview: preview) })
            } catch {
                let message = HistoryFailure.presentation(error)
                self.finishProgress(message)
                self.enqueueOperationNotice(title: profile.name, message: message)
            }
        }
    }
    func confirmCloudBinding(_ profile: CloudConnection, preview: Data) {
        guard !operationInProgress, cloudSetupTask == nil, presentedViewController == nil,
              let bridge = DesktopBridge.shared, CloudConnection.load().contains(profile) else { return }
        showProgress(L10n.get("cloud_connecting"), progress: 0, cancellable: false, indeterminate: true)
        cloudSetupTask = Task { [weak self] in
            guard let self else { return }
            defer { self.cloudSetupTask = nil }
            do {
                let connection = try JSONEncoder().encode(profile)
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    bridge.confirmCloudBinding(connection, preview: preview) { error in
                        if let error { continuation.resume(throwing: error) }
                        else { continuation.resume() }
                    }
                }
                let related = CloudConnection.load().filter {
                    $0.configPath == profile.configPath && $0.remote == profile.remote && $0.kind == profile.kind
                }
                for connection in related { try CloudFileClient.browserClient(connection).disconnect() }
                self.finishProgress(L10n.get("cloud_binding_complete"))
                let active = self.activePane
                let affected = [self.leftPane, self.rightPane].compactMap { $0 }
                    .compactMap { pane -> (CommanderPane, CloudConnection)? in
                        guard let connection = related.first(where: { pane.attachedOnlineBrowser?.connectionIdentifier == "cloud:" + $0.id }) else { return nil }
                        return (pane, connection)
                    }
                for (pane, connection) in affected {
                    pane.closeOnline()
                    self.activePane = pane
                    self.openOnlineBrowser(remote: nil, cloud: connection)
                }
                self.activePane = active
                self.updateDesktopActions()
                self.enqueueOperationNotice(title: profile.name, message: L10n.get("cloud_binding_complete"))
            } catch {
                let message = HistoryFailure.presentation(error)
                self.finishProgress(message)
                self.enqueueOperationNotice(title: profile.name, message: message)
            }
        }
    }
    func saveCloudLocation(_ profile: CloudConnection) throws {
        var profiles = CloudConnection.load()
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[index] = profile }
        else { profiles.append(profile) }
        try CloudConnection.save(profiles)
        var locations = DesktopLocationPreferences.load()
        if let index = locations.firstIndex(where: { $0.path == profile.locationPath }) {
            locations[index].name = profile.name
        } else {
            locations.append(.init(path: profile.locationPath, name: profile.name, enabled: true, custom: true))
        }
        DesktopLocationPreferences.save(locations)
        reloadStorageLocationsBar()
    }

    func closePanes(using location: String) {
        for pane in [leftPane, rightPane].compactMap({ $0 }) {
            OnlinePaneSession.discard(pane.title, forLocation: location)
            if pane.attachedOnlineBrowser?.locationPreferencePath == location { pane.closeOnline() }
        }
    }

    func editCloudConnection(_ profile: CloudConnection, existingConfiguration: Bool = false, customClient: Bool = false) {
        if profile.remote.isEmpty && !existingConfiguration { showCloudWizard(profile, customClient: customClient); return }
        guard presentedViewController == nil, !operationInProgress else { return }
        let alert = UIAlertController(title: profile.name, message: L10n.get("cloud_config_help"), preferredStyle: .alert)
        let fields = [("remote_name", profile.name), ("cloud_remote_name", profile.remote),
                      ("cloud_config_file", profile.configPath), ("cloud_root", profile.root)]
        for (key, value) in fields {
            alert.addTextField { field in
                field.placeholder = L10n.get(key); field.accessibilityLabel = L10n.get(key)
                field.autocorrectionType = .no; field.autocapitalizationType = .none; field.text = value
                field.accessibilityIdentifier = "CloudProfile-\(key)"
            }
        }
        func edited() -> CloudConnection {
            var value = profile
            let fields = alert.textFields ?? []
            if fields.count == 4 {
                value.name = fields[0].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                value.remote = fields[1].text ?? ""; value.configPath = fields[2].text ?? ""; value.root = fields[3].text ?? ""
            }
            return value
        }
        alert.addAction(UIAlertAction(title: L10n.get("cloud_choose_config"), style: .default) { [weak self] _ in
            let current = edited()
            DesktopBridge.shared?.chooseCloudConfiguration(title: L10n.get("cloud_choose_config")) { url in
                guard let self else { return }
                var selected = current
                if let url { selected.configPath = url.resolvingSymlinksInPath().path }
                self.editCloudConnection(selected, existingConfiguration: true)
            }
        })
        alert.addAction(UIAlertAction(title: L10n.get("cloud_test_save"), style: .default) { [weak self] _ in
            guard let self else { return }
            let selected = edited()
            do { try selected.validate() } catch { self.updateGlobalStatus(L10n.get("cloud_invalid")); return }
            if let saved = CloudConnection.load().first(where: { $0.id == selected.id }), selected.isNameOnlyChange(from: saved) {
                do { try self.saveCloudLocation(selected) }
                catch { self.updateGlobalStatus(L10n.get("cloud_invalid")) }
                return
            }
            self.showProgress(L10n.get("cloud_connecting"), progress: 0, cancellable: true, indeterminate: true,
                onCancel: { [weak self] in self?.cloudSetupTask?.cancel() })
            self.cloudSetupTask = Task { [weak self] in
                guard let self else { return }
                defer { self.cloudSetupTask = nil }
                do {
                    _ = try await CloudFileClient.browserClient(selected).children(of: nil)
                    try Task.checkCancellation()
                    let previous = CloudConnection.load().first { $0.id == selected.id }
                    try self.saveCloudLocation(selected)
                    if let previous, previous != selected { self.closePanes(using: previous.locationPath) }
                    self.finishProgress(L10n.get("cloud_connected"))
                    self.openCloudConnection(selected)
                } catch {
                    let nsError = error as NSError
                    let message = error is CancellationError ? L10n.get("history_error_cancelled") : nsError.domain == "OpenCommander.Cloud" ? L10n.get(nsError.localizedDescription) : L10n.get("cloud_request_failed")
                    self.finishProgress(message)
                    self.showScrollableDialog(title: selected.name, message: message)
                }
            }
        })
        if CloudConnection.load().contains(where: { $0.id == profile.id }) {
            alert.addAction(UIAlertAction(title: L10n.get("media_disconnect"), style: .destructive) { [weak self] _ in
                guard let self else { return }
                guard self.canChangeOnlineAccount(for: "cloud:" + profile.id) else {
                    self.updateGlobalStatus(L10n.get("transfer_paths_busy")); return
                }
                var profiles = CloudConnection.load(); profiles.removeAll { $0.id == profile.id }
                do { try CloudConnection.save(profiles) }
                catch { self.updateGlobalStatus(L10n.get("cloud_invalid")); return }
                var entries = DesktopLocationPreferences.load(); entries.removeAll { $0.path == profile.locationPath }; DesktopLocationPreferences.save(entries)
                self.closePanes(using: profile.locationPath)
                self.reloadStorageLocationsBar(); self.updateDesktopActions()
            })
        }
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        present(alert, animated: true)
    }
    func showCloudRepairActions(_ profile: CloudConnection) {
        guard !operationInProgress, presentedViewController == nil, CloudConnection.load().contains(profile) else { return }
        let alert = UIAlertController(title: profile.name, message: L10n.get("cloud_binding_explanation"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.get("cloud_sign_in_again"), style: .default) { [weak self] _ in
            guard let self, self.canChangeOnlineAccount(for: "cloud:" + profile.id) else {
                self?.updateGlobalStatus(L10n.get("transfer_paths_busy")); return
            }
            self.showCloudWizard(profile, replacing: profile)
        })
        alert.addAction(UIAlertAction(title: L10n.get("cloud_binding_reconfirm"), style: .default) { [weak self] _ in
            self?.requestCloudBindingConfirmation(profile)
        })
        alert.addAction(UIAlertAction(title: L10n.get("cloud_choose_config"), style: .default) { [weak self] _ in
            self?.editCloudConnection(profile, existingConfiguration: true)
        })
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        present(alert, animated: true)
    }
    func showCloudWizard(_ profile: CloudConnection, replacing previous: CloudConnection? = nil, customClient: Bool = false) {
        guard cloudWizard == nil, !operationInProgress, presentedViewController == nil else { return }
        let panel = CloudSetupPanel(profile: profile, reconnecting: previous != nil); cloudWizard = panel
        addChild(panel); panel.view.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(panel.view)
        NSLayoutConstraint.activate([
            panel.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            panel.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            panel.view.topAnchor.constraint(equalTo: view.topAnchor),
            panel.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)])
        panel.didMove(toParent: self)
        panel.closeRequested = { [weak self, weak panel] in
            guard let self, let panel else { return }
            panel.cancel(); panel.willMove(toParent: nil); panel.view.removeFromSuperview(); panel.removeFromParent()
            self.cloudWizard = nil; self.applyDeferredAppearanceIfReady()
        }
        panel.existingConfigurationRequested = { [weak self, weak panel] in
            guard let self, let panel else { return }
            panel.cancel(); panel.willMove(toParent: nil); panel.view.removeFromSuperview(); panel.removeFromParent()
            self.cloudWizard = nil
            self.editCloudConnection(profile, existingConfiguration: true)
        }
        panel.becomeFirstResponder()
        panel.openSavedRequested = { [weak self, weak panel] saved in
            guard let self, let panel else { return }
            panel.closeRequested?()
            guard CloudConnection.load().contains(saved),
                  self.activePane?.onlineBrowser?.locationPreferencePath != saved.locationPath else { return }
            self.openCloudConnection(saved)
        }
        panel.completed = { [weak self] selected in
            guard let self else { throw CancellationError() }
            var verified = selected
            if let previous {
                var profiles = CloudConnection.load()
                guard let index = profiles.firstIndex(of: previous), selected.kind == previous.kind,
                      selected.root == previous.root else { throw CloudConnection.failure("cloud_config_changed") }
                guard self.canChangeOnlineAccount(for: "cloud:" + previous.id) else {
                    throw CloudConnection.failure("transfer_paths_busy")
                }
                // The wizard uses a new private configuration until it has
                // signed in and listed the configured folder successfully.
                verified.id = previous.id
                verified.name = previous.name
                profiles[index] = verified
                try CloudConnection.save(profiles)
                self.closePanes(using: previous.locationPath)
            } else {
                var profiles = CloudConnection.load(); profiles.append(verified); try CloudConnection.save(profiles)
                var locations = DesktopLocationPreferences.load()
                locations.append(DesktopLocationPreference(path: verified.locationPath, name: verified.name, enabled: true, custom: true))
                DesktopLocationPreferences.save(locations)
            }
            self.reloadStorageLocationsBar(); self.openCloudConnection(verified)
            return verified
        }
        if previous == nil, profile.kind == "drive" {
            if customClient { panel.prepareCustomGoogleSignIn() }
            else { panel.beginGoogleBrowserSignIn() }
        }
    }
    func openOnlineBrowser(remote: RemoteConnection?, cloud: CloudConnection? = nil,
                                   restored: OnlinePaneSession? = nil, signIn: Bool = false) {
        guard (!operationInProgress || allowsOperationNavigation), presentedViewController == nil else { return }
        guard let pane = activePane ?? leftPane else { return }
        guard canNavigate(pane) else { return }
        activePane = pane
        if pane.onlineNavigation != nil || pane.isBrowsingOnlineArchive { pane.closeOnline() }
        let browser = OneDriveBrowser(remote: remote, cloud: cloud)
        browser.opensMicrosoftSignIn = signIn
        let location = cloud?.locationPath ?? remote?.locationPath ?? "onedrive-online"
        browser.updateLocationName(DesktopLocationPreferences.load().first { $0.path == browser.locationPreferencePath }?.name)
        browser.initialFolderNames = restored?.components
        OnlinePaneSession(location: location, components: restored?.components ?? []).save(pane.title)
        browser.onNavigationSaved = { [weak pane] names in
            guard let pane else { return }
            OnlinePaneSession(location: location, components: names).save(pane.title)
        }
        browser.commander = self
        browser.paneTitle = pane.title
        browser.onStateChanged = { [weak self] in self?.updateDesktopActions() }
        let navigation = UINavigationController(rootViewController: browser)
        navigation.setNavigationBarHidden(true, animated: false)
        navigation.overrideUserInterfaceStyle = darkMode ? .dark : .light
        browser.onClose = { [weak self, weak pane] in
            guard let self, let pane else { return }
            UserDefaults.commander.removeObject(forKey: OnlinePaneSession.key(pane.title))
            pane.closeOnline()
            self.activePane = pane
            self.updateDesktopActions()
            self.restoreLocalLocationStatus(for: pane)
        }
        browser.onActivate = { [weak self, weak pane, weak browser] in
            guard let self, let pane, let browser, pane.onlineBrowser === browser else { return }
            if self.activePane !== pane, !self.operationInProgress {
                self.updateGlobalStatus(browser.locationTitle)
            }
            self.activePane = pane
            self.updateDesktopActions()
        }
        browser.onBrowseArchive = { [weak self, weak pane, weak browser] snapshot, item in
            guard let self, let pane, let browser,
                  pane.showOnlineArchive(snapshot, item: item, browser: browser) else { return false }
            self.updateDesktopActions()
            return true
        }
        addChild(navigation)
        pane.showOnline(navigation)
        navigation.didMove(toParent: self)
        updateDesktopActions()
        if !operationInProgress { updateGlobalStatus(browser.locationTitle) }
        if signIn { browser.connect() }
    }

    func restoreLocalLocationStatus(for pane: CommanderPane) {
        guard !operationInProgress else { return }
        if pane.isBrowsingOnlineArchive {
            updateGlobalStatus(pane.currentDirectory.displayPath())
            return
        }
        let navigationRevision = pane.navigationRevision
        let statusRevision = globalStatusRevision
        localStatusPreparation.prepare(slot: pane.title, url: pane.currentDirectory.url,
            isCurrent: { [weak self, weak pane] in
                guard let self, let pane else { return false }
                return self.activePane === pane && pane.onlineBrowser == nil &&
                    pane.navigationRevision == navigationRevision && self.globalStatusRevision == statusRevision &&
                    !self.operationInProgress
            }, completion: { [weak self] metadata in
                self?.updateGlobalStatus(metadata?.status ?? L10n.get("path_not_found"))
            })
    }

    var inactivePane: CommanderPane? {
        guard let leftPane, let rightPane else { return leftPane ?? rightPane }
        return activePane === leftPane ? rightPane : leftPane
    }

    @discardableResult
    func disconnectCloudConnection(_ profile: CloudConnection) -> Bool {
        guard canChangeOnlineAccount(for: "cloud:" + profile.id) else {
            updateGlobalStatus(L10n.get("transfer_paths_busy"))
            return false
        }
        var profiles = CloudConnection.load()
        profiles.removeAll { $0.id == profile.id }
        do { try CloudConnection.save(profiles) }
        catch { updateGlobalStatus(L10n.get("cloud_invalid")); return false }
        var entries = DesktopLocationPreferences.load()
        entries.removeAll { $0.path == profile.locationPath }
        DesktopLocationPreferences.save(entries)
        closePanes(using: profile.locationPath)
        reloadStorageLocationsBar()
        updateDesktopActions()
        return true
    }

    @discardableResult
    func disconnectRemoteConnection(_ remote: RemoteConnection) -> Bool {
        guard canChangeOnlineAccount(for: "remote:" + remote.id) else {
            updateGlobalStatus(L10n.get("transfer_paths_busy"))
            return false
        }
        do {
            try RemotePasswordStore.shared.remove(remote)
            try RemoteConnection.save(RemoteConnection.load().filter { $0.id != remote.id })
        } catch {
            updateGlobalStatus(HistoryFailure.presentation(error))
            return false
        }
        var entries = DesktopLocationPreferences.load()
        entries.removeAll { $0.path == remote.locationPath }
        DesktopLocationPreferences.save(entries)
        closePanes(using: remote.locationPath)
        reloadStorageLocationsBar()
        updateDesktopActions()
        return true
    }

    @objc func showConnections() {
        guard !operationInProgress, presentedViewController == nil else { return }
        guard let bridge = DesktopBridge.shared else {
            updateGlobalStatus(L10n.get("desktop_bridge_unavailable"))
            return
        }
        let panel = DesktopConnectionsController(bridge: bridge)
        panel.failedSMBLocations = failedSMBLocations
        panel.iPhoneLocationTitle = { [weak self] count in
            self?.connectedIPhonesLocationTitle(count: count, preferences: DesktopLocationPreferences.load())
        }
        panel.openIPhonesRequested = { [weak self] in
            self?.dismiss(animated: true) { [weak self] in self?.openConnectedIPhones() }
        }
        panel.ejectRefusal = { [weak self] volumes in
            guard let self else { return L10n.get("transfer_paths_busy") }
            return self.ejectStorageRefusal(volumes)
        }
        panel.openLocationRequested = { [weak self] url in
            guard let self else { return }
            self.dismiss(animated: true) { [weak self] in
                guard let self else { return }
                self.openLocation(url, in: self.activePane ?? self.leftPane)
            }
        }
        panel.openLocationInOtherPaneRequested = { [weak self] url in
            guard let self else { return }
            self.dismiss(animated: true) { [weak self] in
                guard let self else { return }
                let target = self.inactivePane ?? self.rightPane ?? self.leftPane!
                self.openLocation(url, in: target)
            }
        }
        panel.connectRequested = { [weak self] in self?.dismiss(animated: true) { self?.showConnectToServerDialog() } }
        panel.openSMBRequested = { [weak self] url in
            self?.dismiss(animated: true) { [weak self] in self?.connectSMB(url) }
        }
        panel.oneDriveSignInRequested = { [weak self] in
            self?.dismiss(animated: true) { [weak self] in self?.openOneDriveOnline(signIn: true) }
        }
        panel.openOneDriveRequested = { [weak self] in
            self?.dismiss(animated: true) { [weak self] in self?.openOneDriveOnline() }
        }
        panel.openCloudRequested = { [weak self] profile in
            self?.dismiss(animated: true) { [weak self] in self?.openCloudConnection(profile) }
        }
        panel.openCloudInOtherPaneRequested = { [weak self] profile in
            self?.dismiss(animated: true) { [weak self] in
                guard let self else { return }
                if let target = self.inactivePane { self.activePane = target }
                self.openCloudConnection(profile)
            }
        }
        panel.openRemoteRequested = { [weak self] remote in
            self?.dismiss(animated: true) { [weak self] in self?.openRemoteConnection(remote) }
        }
        panel.openRemoteInOtherPaneRequested = { [weak self] remote in
            self?.dismiss(animated: true) { [weak self] in
                guard let self else { return }
                if let target = self.inactivePane { self.activePane = target }
                self.openRemoteConnection(remote)
            }
        }
        panel.removeCloudRequested = { [weak self] profile in
            self?.disconnectCloudConnection(profile) ?? false
        }
        panel.removeRemoteRequested = { [weak self] remote in
            self?.disconnectRemoteConnection(remote) ?? false
        }
        panel.removeSMBRequested = { [weak self] path in
            guard let self else { return }
            var entries = DesktopLocationPreferences.load()
            entries.removeAll { $0.path == path }
            DesktopLocationPreferences.save(entries)
            self.reloadStorageLocationsBar()
        }
        panel.cloudRepairRequested = { [weak self] profile in
            self?.dismiss(animated: true) { [weak self] in self?.showCloudRepairActions(profile) }
        }
        panel.remoteRepairRequested = { [weak self] remote in
            self?.dismiss(animated: true) { [weak self] in
                guard let self, RemoteConnection.load().contains(remote) else { return }
                self.presentLocationSettings(focusing: remote.locationPath, editing: remote)
            }
        }
        panel.addCloudRequested = { [weak self] kind, name, customClient in
            self?.dismiss(animated: true) { [weak self] in
                guard let self else { return }
                let base = CommanderProfile.alternate?.directory ?? HostFileSystem.homeDirectory
                    .appendingPathComponent("Library/Application Support/OpenCommander")
                let config = base.appendingPathComponent("Cloud/rclone.conf").path
                let profile = CloudConnection(name: name + " online", kind: kind, remote: "", configPath: config)
                self.editCloudConnection(profile, customClient: customClient)
            }
        }
        panel.applicationRequested = { [weak self] url in
            self?.dismiss(animated: true) {
                bridge.openFile(url, application: nil) { _, error in
                    if let error { self?.updateGlobalStatus(HistoryFailure(error).message) }
                }
            }
        }
        panel.volumesChanged = { [weak self] in self?.reloadStorageLocationsBar(); self?.refreshAllPanes(clearSelectionIn: []) }
        let navigation = UINavigationController(rootViewController: panel)
        navigation.modalPresentationStyle = .formSheet
        navigation.overrideUserInterfaceStyle = darkMode ? .dark : .light
        present(navigation, animated: true)
        updateGlobalStatus(L10n.get("connections"))
    }

    @objc func showConnectToServerDialog() {
#if targetEnvironment(macCatalyst)
        if DesktopBridge.shared != nil {
            guard !smbMountInProgress, presentedViewController == nil else { return }
            let setup = ServerConnectionSetupController()
            setup.onSMB = { [weak self] url, user, password, name, reply in
                guard let self else { reply(.failure(CancellationError())); return }
                self.mountSMBLocation(url, user: user, password: password) { result in
                    if case .success = result {
                        let defaultName = url.lastPathComponent.isEmpty ? (url.host ?? "SMB") : url.lastPathComponent
                        var locations = DesktopLocationPreferences.load()
                        if !locations.contains(where: { $0.path == url.absoluteString }) {
                            locations.append(DesktopLocationPreference(path: url.absoluteString, name: name ?? defaultName,
                                enabled: true, custom: true))
                            DesktopLocationPreferences.save(locations)
                        }
                        self.reloadStorageLocationsBar()
                    }
                    reply(result)
                }
            }
            setup.onMountedShareOpened = { [weak self] url in
                guard let self else { return }
                self.openLocation(url, in: self.activePane ?? self.leftPane)
            }
            setup.onWebDAV = { [weak self] url, user, password, reply in
                guard let self, let bridge = DesktopBridge.shared else {
                    reply(nil, RemoteConnection.failure("server_connection_failed"))
                    return
                }
                bridge.mountWebDAVShare(url, user: user, password: password) { [weak self] location, error in
                    if location != nil { self?.reloadStorageLocationsBar() }
                    reply(location, error)
                }
            }
            setup.onSystemOpen = { [weak self] url in
                UIApplication.shared.open(url, options: [:]) { opened in
                    self?.updateGlobalStatus(L10n.get(opened ? "server_connection_opened" : "server_connection_failed"))
                }
            }
            setup.onRemoteVerified = { [weak self] profile, password, remember in
                guard let self else { throw CancellationError() }
                var connection = profile
                try RemotePasswordStore.shared.update(&connection, previous: nil, password: password, remember: remember)
                do { try RemoteConnection.save(RemoteConnection.load() + [connection]) }
                catch {
                    try? RemotePasswordStore.shared.remove(connection)
                    throw error
                }
                var locations = DesktopLocationPreferences.load()
                locations.append(DesktopLocationPreference(path: connection.locationPath, name: connection.name,
                                                           enabled: true, custom: true))
                DesktopLocationPreferences.save(locations)
                self.reloadStorageLocationsBar()
                return connection
            }
            setup.onRemoteOpened = { [weak self] in self?.openRemoteConnection($0) }
            let navigation = UINavigationController(rootViewController: setup)
            navigation.modalPresentationStyle = .formSheet
            navigation.preferredContentSize = CGSize(width: 560, height: 580)
            navigation.overrideUserInterfaceStyle = darkMode ? .dark : .light
            present(navigation, animated: true)
            return
        }
#endif
        let alert = UIAlertController(
            title: L10n.get("connect_to_server"),
            message: L10n.get("server_address_prompt"),
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.placeholder = "nas.local"
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            field.keyboardType = .URL
        }
        alert.addAction(UIAlertAction(title: L10n.get("connect"), style: .default) { [weak alert] _ in
            guard let address = alert?.textFields?.first?.text,
                  let url = RemoteConnection.desktopShareURL(address) else {
                self.updateGlobalStatus(L10n.get("invalid_server_address"))
                return
            }
#if targetEnvironment(macCatalyst)
            if url.scheme?.lowercased() == "smb", DesktopBridge.shared != nil {
                self.connectSMB(url)
                return
            }
#endif
            UIApplication.shared.open(url, options: [:]) { opened in
                self.updateGlobalStatus(L10n.get(opened ? "server_connection_opened" : "server_connection_failed"))
            }
        })
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        present(alert, animated: true)
    }

#if targetEnvironment(macCatalyst)
    private func mountSMBLocation(_ url: URL, user: String? = nil, password: String? = nil,
                                  completion: @escaping (Result<URL, Error>) -> Void) {
        guard !smbMountInProgress, let bridge = DesktopBridge.shared else {
            completion(.failure(RemoteConnection.failure("server_connection_failed"))); return
        }
        guard let share = RemoteConnection.desktopSMBMount(url) else {
            completion(.failure(RemoteConnection.failure("invalid_server_address"))); return
        }
        let savedURL = RemoteConnection.savedSMBLocationURL(url.absoluteString)
        smbMountInProgress = true
        let mounted: (Int32, URL?) -> Void = { [weak self] status, mountPoint in
            guard let self else { return }
            self.smbMountInProgress = false
            if status == 0, let mountPoint {
                if let savedURL { self.failedSMBLocations.remove(savedURL) }
                let directory = share.directory.reduce(mountPoint) { $0.appendingNativePath($1, isDirectory: true) }
                completion(.success(directory))
            } else if status == ECANCELED || status == -128 {
                completion(.failure(CancellationError()))
            } else {
                if let savedURL { self.failedSMBLocations.insert(savedURL) }
                completion(.failure(RemoteConnection.failure(RemoteConnection.desktopSMBFailureMessageKey(status))))
            }
        }
        guard user == nil, password == nil, share.root.pathComponents.count > 1 else {
            bridge.mountSMBShare(share.root, user: user, password: password, completion: mounted)
            return
        }
        // An already mounted share can be opened through its existing macOS
        // session. An address without a share still needs the system picker.
        DispatchQueue.global(qos: .utility).async {
            let matches = HostFileSystem.mountedStorageLocations(in: URL(fileURLWithPath: "/Volumes", isDirectory: true))
                .filter { $0.smbShareURL.map { RemoteConnection.matchesSMBMount($0, requested: share.root) } == true }
            DispatchQueue.main.async {
                if matches.count == 1, let location = matches.first {
                    mounted(0, location.url)
                } else {
                    bridge.mountSMBShare(share.root, user: nil, password: nil, completion: mounted)
                }
            }
        }
    }

    func connectSMB(_ url: URL) {
        guard !smbMountInProgress else { return }
        let pane = activePane ?? leftPane
        let revision = pane?.navigationRevision
        updateGlobalStatus(L10n.get("connect_to_server"))
        mountSMBLocation(url) { [weak self, weak pane] result in
            guard let self else { return }
            switch result {
            case .success(let directory):
                self.reloadStorageLocationsBar()
                if let pane, (self.activePane ?? self.leftPane) === pane, pane.navigationRevision == revision, self.canNavigate(pane) {
                    self.openLocation(directory, in: pane)
                } else {
                    self.updateGlobalStatus(L10n.get("volume_operation_complete"))
                }
            case .failure(let error) where error is CancellationError:
                self.updateGlobalStatus(L10n.get("history_error_cancelled"))
            case .failure(let error):
                let message = HistoryFailure.presentation(error)
                self.updateGlobalStatus(message)
                self.enqueueOperationNotice(title: L10n.get("connect_to_server"), message: message)
            }
        }
    }
#endif

    func showFullDiskAccessOnboarding() {
        let alert = UIAlertController(
            title: L10n.get("full_disk_access_title"),
            message: L10n.get("full_disk_access_message"),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: L10n.get("open_system_settings"), style: .default) { _ in
            self.openSystemSettings(
                "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
                status: L10n.get("full_disk_access_opened")
            )
        })
        alert.addAction(UIAlertAction(title: L10n.get("check_access"), style: .default) { _ in
            self.refreshFullDiskAccessStatus(showFeedback: true)
        })
        alert.addAction(UIAlertAction(title: L10n.get("later"), style: .cancel))
        present(alert, animated: true)
    }

    func refreshFullDiskAccessStatus(showFeedback: Bool) {
        DispatchQueue.global(qos: .utility).async {
            let status = HostFileSystem.fullDiskAccessStatus()
            DispatchQueue.main.async {
                self.fullDiskAccessStatus = status
                if status == .granted {
                    UserDefaults.commander.set(true, forKey: "mac_full_disk_access_onboarding_shown")
                    self.leftPane?.refreshFiles()
                    self.rightPane?.refreshFiles()
                }
                guard showFeedback else { return }
                switch status {
                case .granted:
                    self.updateGlobalStatus(L10n.get("full_disk_access_granted"))
                case .denied:
                    self.updateGlobalStatus(L10n.get("full_disk_access_denied"))
                case .unavailable:
                    self.updateGlobalStatus(L10n.get("full_disk_access_unavailable"))
                }
            }
        }
    }

    var hasBundledNTFSWriteSupport: Bool {
        let module = Bundle.main.bundleURL.appendingPathComponent("Contents/Extensions/OpenCommanderNTFSModule.appex")
        return Bundle(url: module)?.object(forInfoDictionaryKey: "OpenCommanderNTFSWriteCondition") as? String == "OPENCOMMANDER_NTFS3G_EXPERIMENTAL"
    }

    func showNTFSExtensionOnboarding() {
        if hasBundledNTFSWriteSupport, let bridge = DesktopBridge.shared {
            bridge.showNTFSWriteSettings()
            return
        }
        let module = Bundle.main.bundleURL.appendingPathComponent("Contents/Extensions/OpenCommanderNTFSModule.appex")
        let extensionBundle = Bundle(url: module)
        let extensionName = extensionBundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "OpenCommander NTFS"
        let alert = UIAlertController(
            title: L10n.get("ntfs_extension_title"),
            message: L10n.get("ntfs_extension_message", extensionName),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: L10n.get("open_system_settings"), style: .default) { _ in
            self.openSystemSettings("x-apple.systempreferences:com.apple.LoginItems-Settings.extension", status: nil)
        })
        alert.addAction(UIAlertAction(title: L10n.get("later"), style: .cancel))
        present(alert, animated: true)
    }

    func openSystemSettings(_ value: String, status: String?) {
        guard let url = URL(string: value) else { return }
        UIApplication.shared.open(url, options: [:]) { opened in
            if opened, let status { self.updateGlobalStatus(status) }
        }
    }
#endif
}
