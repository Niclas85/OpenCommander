import UIKit

#if targetEnvironment(macCatalyst)
extension ViewController {
    func createStorageLocationsBar() -> UIView {
        let controlsHeight: CGFloat = 30
        let verticalInset: CGFloat = 4
        let scrollIndicatorSpace: CGFloat = 20
        let container = UIView()
        container.backgroundColor = theme.headerBackground
        container.layer.borderColor = theme.panelBorder.cgColor
        container.layer.borderWidth = 1
        container.layer.cornerRadius = 9
        container.heightAnchor.constraint(
            equalToConstant: controlsHeight + scrollIndicatorSpace + 2 * verticalInset
        ).isActive = true

        let title = UILabel()
        title.text = L10n.get("locations")
        title.textColor = theme.secondaryText
        title.font = .boldSystemFont(ofSize: 11)
        title.setContentHuggingPriority(.required, for: .horizontal)

        let scrollView = UIScrollView()
        scrollView.accessibilityIdentifier = "StorageLocationsScroll"
        scrollView.showsHorizontalScrollIndicator = true
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.alwaysBounceHorizontal = true

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)
        storageLocationsStack = stack
        let interaction = DesktopLocationBarInteraction(stack: stack, scroll: scrollView)
        interaction.moved = { [weak self] source, target, before in self?.reorderLocation(source, target: target, before: before) }
        interaction.cloudPropertiesRequested = { [weak self] path in self?.showCloudCapacity(path) }
        interaction.editRequested = { [weak self] path in self?.editLocationFromBar(path) }
        interaction.ejectRequested = { [weak self] path in self?.ejectStorageLocation(path) }
        interaction.openInOtherPaneRequested = { [weak self] path in self?.openLocationFromBar(path, inOtherPane: true, newTab: false) }
        interaction.openInNewTabRequested = { [weak self] path in self?.openLocationFromBar(path, inOtherPane: false, newTab: true) }
        interaction.hideRequested = { [weak self] path in self?.hideLocationFromBar(path) }
        interaction.ended = { [weak self] in
            guard let self, let pending = self.deferredLocations else { return }
            self.deferredLocations = nil; self.renderStorageLocationsBar(discoveredLocations: pending)
        }
        locationBarInteraction = interaction

        let pinButton = UIButton(type: .system)
        pinButton.setImage(UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)), for: .normal)
        pinButton.tintColor = theme.primaryText
        pinButton.backgroundColor = theme.buttonBackground
        pinButton.layer.borderColor = theme.pathBorder.cgColor
        pinButton.layer.borderWidth = 1
        pinButton.layer.cornerRadius = 6
        pinButton.widthAnchor.constraint(equalToConstant: 26).isActive = true
        pinButton.heightAnchor.constraint(equalToConstant: 26).isActive = true
        pinButton.accessibilityIdentifier = "LocationPinCurrentButton"
        pinButton.accessibilityLabel = L10n.get("location_pin_current")
        pinButton.toolTip = L10n.get("location_pin_current")
        pinButton.addAction(UIAction { [weak self] _ in self?.pinActiveFolderToLocationsBar() }, for: .touchUpInside)

        let trash = UIButton(type: .system)
        trash.setImage(UIImage(systemName: "trash"), for: .normal)
        trash.setTitle(" " + L10n.get("trash"), for: .normal)
        trash.accessibilityIdentifier = "LocationTrash"
        trash.setContentCompressionResistancePriority(.required, for: .horizontal)
        trash.addAction(UIAction { [weak self] _ in self?.showTrashPanel() }, for: .touchUpInside)
        let row = UIStackView(arrangedSubviews: [title, scrollView, trash, pinButton])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: container.topAnchor, constant: verticalInset),
            row.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -verticalInset),
            row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -6),
            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stack.heightAnchor.constraint(equalToConstant: controlsHeight),
            // Keep the reserved strip in the scroll viewport and lock vertical scrolling.
            scrollView.contentLayoutGuide.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -scrollIndicatorSpace)
        ])

        reloadStorageLocationsBar()
        return container
    }

    func reloadStorageLocationsBar() {
        guard storageLocationsStack != nil else { return }
        locationBookmarkCache.retryFailures()
        connectedIPhones = DesktopBridge.shared?.connectedIPhones() ?? []
        // Profile edits must appear immediately, even when slow filesystem
        // discovery is still pending. That probe only refreshes drive data.
        renderStorageLocationsBar(discoveredLocations: lastDiscoveredLocations)
        refreshUnmountedStorageDevices()
        guard !storageLocationsRefreshPending else { return }
        storageLocationsRefreshPending = true
        storageLocationsRefreshGeneration += 1
        let generation = storageLocationsRefreshGeneration

        let bridge = DesktopBridge.shared
        DispatchQueue.global(qos: .utility).async {
            let discoveredLocations = HostFileSystem.availableStorageLocations()
            let ejectable = discoveredLocations.reduce(into: [String: URL]()) { paths, location in
                guard location.kind != .cloudStorage,
                      bridge?.isEjectableVolume(location.url) == true else { return }
                paths[location.preferencePath] = location.url
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.storageLocationsRefreshGeneration == generation else { return }
                self.storageLocationsRefreshPending = false
                self.ejectableStorageLocations = ejectable
                self.renderStorageLocationsBar(discoveredLocations: discoveredLocations)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, self.storageLocationsRefreshGeneration == generation, self.storageLocationsRefreshPending else { return }
            self.storageLocationsRefreshPending = false
            self.storageLocationsRefreshGeneration += 1
        }
    }

    @objc func usbDevicesChanged() {
        refreshUnmountedStorageDevices()
        let phones = DesktopBridge.shared?.connectedIPhones() ?? []
        guard phones != connectedIPhones else { return }
        connectedIPhones = phones
        renderStorageLocationsBar(discoveredLocations: lastDiscoveredLocations)
    }

    private func refreshUnmountedStorageDevices() {
        guard unmountedStorageRefresh == nil, mountingStorageDevice == nil, let bridge = DesktopBridge.shared else { return }
        let request = UUID()
        unmountedStorageRefresh = request
        bridge.unmountedVolumes { [weak self] devices, _ in
            guard let self, self.unmountedStorageRefresh == request else { return }
            self.unmountedStorageRefresh = nil
            let mountable = devices.filter { $0["mediaEntryID"] != nil }
            guard mountable != self.unmountedStorageDevices else { return }
            self.unmountedStorageDevices = mountable
            self.renderStorageLocationsBar(discoveredLocations: self.lastDiscoveredLocations)
        }
    }

    private func mountStorageDevice(_ identifier: String, attachment: String) {
        guard mountingStorageDevice == nil, let bridge = DesktopBridge.shared,
              let device = unmountedStorageDevices.first(where: { $0["identifier"] == identifier && $0["mediaEntryID"] == attachment }),
              let pane = activePane ?? leftPane, canNavigate(pane) else { return }
        let revision = pane.navigationRevision
        unmountedStorageRefresh = nil
        mountingStorageDevice = attachment
        renderStorageLocationsBar(discoveredLocations: lastDiscoveredLocations)
        updateGlobalStatus(L10n.get("mount_volume"))
        bridge.mountVolume(device) { [weak self, weak pane] url, error in
            guard let self else { return }
            self.mountingStorageDevice = nil
            if error == nil { self.unmountedStorageDevices.removeAll { $0["mediaEntryID"] == attachment } }
            self.reloadStorageLocationsBar()
            if let error {
                let message = HistoryFailure(error).message
                self.updateGlobalStatus(message)
                self.enqueueOperationNotice(title: L10n.get("mount_volume"), message: message)
            } else if let url, let pane, (self.activePane ?? self.leftPane) === pane,
                      pane.navigationRevision == revision, self.canNavigate(pane) {
                self.openLocation(url, in: pane)
            } else {
                self.updateGlobalStatus(L10n.get("volume_operation_complete"))
            }
        }
    }

    func ejectStorageRefusal(_ volumes: [URL], checkingForeground: Bool = true) -> String? {
        // Paused transfers may still reserve files on the volume.
        if (checkingForeground && operationInProgress) || mountingStorageDevice != nil ||
            transferQueue?.conflicts(writing: volumes) == true ||
            cloudTransferQueue?.conflictsLocal(writing: volumes) == true {
            return L10n.get("transfer_paths_busy")
        }
        return nil
    }

    private func ejectStorageLocation(_ path: String) {
        guard presentedViewController == nil, let bridge = DesktopBridge.shared,
              let url = ejectableStorageLocations[path] else { return }
        let title = L10n.get("eject_volume")
        if let refusal = ejectStorageRefusal([url]) {
            updateGlobalStatus(refusal)
            enqueueOperationNotice(title: title, message: refusal)
            return
        }
        showProgress(title, progress: 0, indeterminate: true)
        bridge.ejectVolume(url, refusal: { [weak self] volumes in
            guard let self else { return L10n.get("transfer_paths_busy") }
            return self.ejectStorageRefusal(volumes, checkingForeground: false)
        }) { [weak self] error in
            guard let self else { return }
            let failure = error.map { HistoryFailure($0).message }
            self.finishProgress(failure ?? L10n.get("volume_operation_complete"))
            if failure == nil {
                // Ignore discovery started before macOS confirmed the eject.
                self.storageLocationsRefreshGeneration += 1
                self.storageLocationsRefreshPending = false
                self.ejectableStorageLocations.removeValue(forKey: path)
                self.renderStorageLocationsBar(discoveredLocations: self.lastDiscoveredLocations.filter { $0.url != url })
                self.updateGlobalStatus(L10n.get("volume_operation_complete"))
            }
            self.reloadStorageLocationsBar()
            self.refreshAllPanes(clearSelectionIn: [])
            if let failure { self.enqueueOperationNotice(title: title, message: failure) }
        }
    }

    func renderStorageLocationsBar(discoveredLocations: [HostFileSystem.StorageLocation]) {
        guard let stack = storageLocationsStack else { return }
        if locationBarInteraction?.isDragging == true { deferredLocations = discoveredLocations; return }
        for mount in HostFileSystem.disconnectedMounts(previous: lastDiscoveredLocations, current: discoveredLocations) {
            pendingDisconnectedMounts[mount.preferencePath] = mount
        }
        lastDiscoveredLocations = discoveredLocations
        if !operationInProgress, !pendingDisconnectedMounts.isEmpty {
            let detached = Array(pendingDisconnectedMounts.values)
            pendingDisconnectedMounts.removeAll()
            for pane in [leftPane, rightPane].compactMap({ $0 }) where pane.onlineNavigation == nil {
                if let mount = pane.leaveDisconnectedMounts(detached), activePane === pane {
                    updateGlobalStatus("\(mount.displayName) · \(L10n.get("location_disconnected"))")
                }
            }
            updateDesktopActions()
        }
        let preferences = DesktopLocationPreferences.load()
        for pane in [leftPane, rightPane] {
            guard let browser = pane?.onlineBrowser else { continue }
            browser.updateLocationName(preferences.first { $0.path == browser.locationPreferencePath }?.name)
        }
        locationBookmarkCache.prepare(preferences) { [weak self] originalPath, resolvedURL in
            guard let self else { return }
            self.lastLocationsFingerprint = nil
            self.renderStorageLocationsBar(discoveredLocations: self.lastDiscoveredLocations)
            // A restored pane may have listed before its saved grant became
            // ready. Retry only covered local panes; never change navigation.
            guard let resolvedURL,
                  let current = DesktopLocationPreferences.load().first(where: { $0.path == originalPath }),
                  self.locationBookmarkCache.url(for: current) == resolvedURL else { return }
            for pane in [self.leftPane, self.rightPane].compactMap({ $0 }) where pane.onlineNavigation == nil {
                guard let directory = pane.currentDirectory,
                      DesktopLocationPreferences.containsDirectory(directory.url, originalPath: originalPath, resolvedURL: resolvedURL) else { continue }
                pane.refreshAfterRestoringLocationAccess()
            }
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        var fingerprint = (try? encoder.encode(preferences)) ?? Data()
        fingerprint.append((try? encoder.encode(RemoteConnection.load())) ?? Data())
        fingerprint.append((try? encoder.encode(CloudConnection.load())) ?? Data())
        fingerprint.append((try? encoder.encode(connectedIPhones)) ?? Data())
        fingerprint.append((try? encoder.encode(unmountedStorageDevices)) ?? Data())
        fingerprint.append((try? encoder.encode(ejectableStorageLocations)) ?? Data())
        fingerprint.append(Data((mountingStorageDevice ?? "").utf8))
        fingerprint.append(Data((L10n.currentLanguage + discoveredLocations.map { $0.url.path + $0.preferencePath + $0.displayName + String($0.visibleByDefault) + ($0.externalProvider ?? "") }.joined(separator: "\n")).utf8))
        if !stack.arrangedSubviews.isEmpty && fingerprint == lastLocationsFingerprint { return }
        lastLocationsFingerprint = fingerprint
        stack.arrangedSubviews.forEach {
            stack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        var locations: [(name: String, url: URL, category: String, preferencePath: String)] = [
            (L10n.get("mac_location"), URL(fileURLWithPath: "/", isDirectory: true), L10n.get("mac_location"), URL(fileURLWithPath: "/", isDirectory: true).standardizedFileURL.path),
            (L10n.get("home_folder"), HostFileSystem.homeDirectory, L10n.get("home_folder"), HostFileSystem.homeDirectory.standardizedFileURL.path),
            (L10n.get("downloads_folder"), HostFileSystem.downloadsDirectory, L10n.get("downloads_folder"), HostFileSystem.downloadsDirectory.standardizedFileURL.path),
            (L10n.get("location_desktop"), HostFileSystem.desktopDirectory, L10n.get("home_folder"), HostFileSystem.desktopDirectory.standardizedFileURL.path),
            (L10n.get("location_documents"), HostFileSystem.homeDirectory.appendingPathComponent("Documents", isDirectory: true), L10n.get("home_folder"), HostFileSystem.homeDirectory.appendingPathComponent("Documents", isDirectory: true).standardizedFileURL.path)
        ]
        for location in discoveredLocations {
            let category: String
            switch location.kind {
            case .externalDrive: category = L10n.get("external_drive")
            case .networkShare: category = L10n.get("network_share")
            case .cloudStorage: category = L10n.get("cloud_storage")
            }
            let path = location.preferencePath
            let preference = preferences.first { $0.path == path }
            if !location.visibleByDefault && preference?.visibilityConfigured != true && preference?.custom != true { continue }
            let name = location.displayName
            locations.append((name, location.url, category, location.preferencePath))
        }

        var addedPaths = Set<String>()
        for entry in preferences where entry.custom && entry.enabled {
            if entry.path.hasPrefix("remote://") || entry.path.hasPrefix("cloud://") { continue }
            if entry.path.hasPrefix("smb://") {
                guard let url = RemoteConnection.savedSMBLocationURL(entry.path),
                      addedPaths.insert(entry.path).inserted else { continue }
                let button = miniButton(label: entry.name)
                decorateSymbolButton(button, symbol: "externaldrive.connected.to.line.below", tint: .systemIndigo)
                button.accessibilityIdentifier = "Location-\(entry.path)"
                button.accessibilityLabel = "SMB: " + entry.name
                button.toolTip = url.absoluteString
                button.addAction(UIAction { [weak self] _ in
                    guard let self, self.locationBarInteraction?.allowsActivation != false,
                          DesktopLocationPreferences.load().contains(where: { $0.path == entry.path && $0.enabled }) else { return }
                    self.connectSMB(url)
                }, for: .touchUpInside)
                stack.addArrangedSubview(button)
                continue
            }
            let url = locationBookmarkCache.url(for: entry) ?? URL(fileURLWithPath: entry.path, isDirectory: true)
            locations.append((entry.name, url, L10n.get("choose_folder"), entry.path))
        }
        for remote in RemoteConnection.load() {
            let preference = preferences.first { $0.path == remote.locationPath }
            guard preference?.enabled != false else { continue }
            let button = miniButton(label: preference?.name ?? remote.name)
            decorateProviderButton(button, provider: remote.scheme == "sftp" ? "ProviderSFTP" : "ProviderFTP")
            button.accessibilityIdentifier = "Location-\(remote.locationPath)"
            button.accessibilityLabel = remote.scheme.uppercased() + ": " + (preference?.name ?? remote.name)
            button.toolTip = remote.displayAddress + " · " + remote.scheme.uppercased()
            let remoteID = remote.id
            button.addAction(UIAction { [weak self] _ in
                guard let self, self.locationBarInteraction?.allowsActivation != false,
                      let current = RemoteConnection.load().first(where: { $0.id == remoteID }) else { return }
                self.openRemoteConnection(current)
            }, for: .touchUpInside)
            stack.addArrangedSubview(button)
        }
        for cloud in CloudConnection.load() {
            let preference = preferences.first { $0.path == cloud.locationPath }
            guard preference?.enabled != false else { continue }
            let button = miniButton(label: preference?.name ?? cloud.name)
            button.accessibilityIdentifier = "Location-\(cloud.locationPath)"
            button.toolTip = cloud.readableSubtitle
            if let icon = cloud.providerIconName {
                decorateProviderButton(button, provider: icon)
            }
            let cloudID = cloud.id
            button.addAction(UIAction { [weak self] _ in
                guard let self, self.locationBarInteraction?.allowsActivation != false,
                      let current = CloudConnection.load().first(where: { $0.id == cloudID }) else { return }
                self.openCloudConnection(current)
            }, for: .touchUpInside)
            stack.addArrangedSubview(button)
        }
        let onlinePreference = preferences.first { $0.path == DesktopLocationPreferences.oneDriveOnlinePath }
        if onlinePreference?.enabled != false {
            let online = miniButton(label: onlinePreference?.name ?? "OneDrive online")
            online.accessibilityIdentifier = "Location-OneDriveOnline"
            online.toolTip = L10n.get("onedrive_online_location_help")
            decorateProviderButton(online, provider: "ProviderOneDrive")
            online.addAction(UIAction { [weak self] _ in
                guard self?.locationBarInteraction?.allowsActivation != false else { return }
                self?.openOneDriveOnline()
            }, for: .touchUpInside)
            stack.addArrangedSubview(online)
        }
        for location in locations where addedPaths.insert(location.preferencePath).inserted {
            let preference = preferences.first { $0.path == location.preferencePath }
            if preference?.enabled == false { continue }
            let button = UIButton(type: .system)
            let stockHomeNames = ["Home Folder", "Benutzerordner"]
            let discovered = discoveredLocations.first { $0.url == location.url }
            let legacyName = discovered?.previousDefaultNames.contains(preference?.name ?? "") == true
            let title = legacyName ? location.name : location.url == HostFileSystem.homeDirectory && stockHomeNames.contains(preference?.name ?? "")
                ? L10n.get("home_folder") : preference?.name ?? location.name
            button.setTitle(title, for: .normal)
            let provider = HostFileSystem.cloudClientName(for: location.url)
            if let icon = ["drive": "ProviderDrive", "onedrive": "ProviderOneDrive", "dropbox": "ProviderDropbox",
                           "iclouddrive": "ProviderICloud"][discovered?.externalProvider ?? ""] {
                decorateProviderButton(button, provider: icon)
            } else if let icon = ["OneDrive": "ProviderOneDrive", "Google Drive": "ProviderDrive", "Dropbox": "ProviderDropbox"][provider ?? ""] {
                decorateProviderButton(button, provider: icon)
            } else if location.url.path.contains("com~apple~CloudDocs") {
                decorateProviderButton(button, provider: "ProviderICloud")
            } else {
                let (symbol, tint) = localLocationSymbol(for: location.preferencePath, kind: discovered?.kind)
                decorateSymbolButton(button, symbol: symbol, tint: tint)
            }
            button.toolTip = location.url.path
            button.setTitleColor(theme.primaryText, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 11, weight: .medium)
            button.titleLabel?.lineBreakMode = .byTruncatingMiddle
            button.widthAnchor.constraint(lessThanOrEqualToConstant: 210).isActive = true
            button.backgroundColor = theme.buttonBackground
            button.layer.borderColor = theme.pathBorder.cgColor
            button.layer.borderWidth = 1
            button.layer.cornerRadius = 6
            button.contentEdgeInsets = UIEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
            button.accessibilityLabel = "\(location.category): \(title)"
            button.accessibilityIdentifier = "Location-\(location.preferencePath)"
            button.accessibilityValue = ["drive": "Google Drive", "onedrive": "OneDrive", "dropbox": "Dropbox",
                                         "iclouddrive": "iCloud Drive"][discovered?.externalProvider ?? ""]
            if let preference, locationBookmarkCache.isPreparing(preference) {
                button.isEnabled = false
                button.accessibilityValue = L10n.get("transfer_preparing_paths")
            }
            button.addAction(UIAction { [weak self] _ in
                guard let self, self.locationBarInteraction?.allowsActivation != false, let pane = self.activePane ?? self.leftPane else { return }
                if let preference, preference.custom, preference.bookmark != nil {
                    // The cache owns the display lease. An activated pane keeps
                    // an independent balanced scope if its place is later hidden.
                    guard let current = DesktopLocationPreferences.load().first(where: { $0.path == preference.path }),
                          current.enabled, current.bookmark == preference.bookmark else { return }
                    if !self.securityScopedURLs.contains(location.url), location.url.startAccessingSecurityScopedResource() {
                        self.securityScopedURLs.append(location.url)
                    }
                }
                self.openLocation(location.url, in: pane)
            }, for: .touchUpInside)
            if ejectableStorageLocations[location.preferencePath] == location.url {
                let eject = UIButton(type: .system)
                eject.setImage(UIImage(systemName: "eject.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11)), for: .normal)
                eject.tintColor = theme.primaryText
                eject.backgroundColor = theme.buttonBackground
                eject.layer.borderColor = theme.pathBorder.cgColor
                eject.layer.borderWidth = 1
                eject.layer.cornerRadius = 6
                eject.widthAnchor.constraint(equalToConstant: 26).isActive = true
                eject.accessibilityIdentifier = "EjectLocation-\(location.preferencePath)"
                eject.accessibilityLabel = "\(L10n.get("eject_volume")): \(title)"
                eject.toolTip = eject.accessibilityLabel
                eject.addAction(UIAction { [weak self] _ in
                    guard let self, self.locationBarInteraction?.allowsActivation != false else { return }
                    self.ejectStorageLocation(location.preferencePath)
                }, for: .touchUpInside)

                let group = UIStackView(arrangedSubviews: [button, eject])
                group.spacing = 2
                eject.heightAnchor.constraint(equalTo: button.heightAnchor).isActive = true
                stack.addArrangedSubview(group)
            } else {
                stack.addArrangedSubview(button)
            }
        }
        for device in unmountedStorageDevices {
            guard let identifier = device["identifier"], let attachment = device["mediaEntryID"], let name = device["name"] else { continue }
            let button = miniButton(label: name)
            button.setImage(UIImage(systemName: "externaldrive.badge.plus"), for: .normal)
            button.accessibilityIdentifier = "MountLocation-\(identifier)"
            button.accessibilityLabel = "\(L10n.get("mount_volume")): \(name)"
            button.toolTip = button.accessibilityLabel
            button.isEnabled = mountingStorageDevice == nil
            button.addAction(UIAction { [weak self] _ in
                self?.mountStorageDevice(identifier, attachment: attachment)
            }, for: .touchUpInside)
            stack.addArrangedSubview(button)
        }
        let iPhonePath = DesktopLocationPreferences.connectedIPhonesPath
        if let title = connectedIPhonesLocationTitle(count: connectedIPhones.count, preferences: preferences) {
            let button = miniButton(label: title)
            button.setImage(UIImage(systemName: "iphone", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14)), for: .normal)
            button.tintColor = theme.buttonText
            button.imageEdgeInsets = UIEdgeInsets(top: 0, left: -3, bottom: 0, right: 3)
            button.accessibilityIdentifier = "Location-\(iPhonePath)"
            button.accessibilityLabel = title
            button.accessibilityHint = L10n.get("import_photos_videos")
            button.toolTip = L10n.get("import_photos_videos")
            button.addAction(UIAction { [weak self] _ in
                guard let self, self.locationBarInteraction?.allowsActivation != false else { return }
                self.openConnectedIPhones()
            }, for: .touchUpInside)
            stack.addArrangedSubview(button)
        }
        let order = preferences.enumerated().reduce(into: [String: Int]()) { result, entry in result[entry.element.path] = entry.offset }
        let sorted = stack.arrangedSubviews.enumerated().sorted { a, b in
            func rank(_ view: UIView) -> Int {
                guard let identifier = locationBarButton(in: view)?.accessibilityIdentifier else { return Int.max }
                guard identifier.hasPrefix("Location-") else { return Int.max }
                let path = identifier == "Location-OneDriveOnline" ? DesktopLocationPreferences.oneDriveOnlinePath : String(identifier.dropFirst("Location-".count))
                return order[path] ?? (path == iPhonePath ? Int.min : Int.max)
            }
            let left = rank(a.element), right = rank(b.element)
            return left == right ? a.offset < b.offset : left < right
        }.map(\.element)
        for item in sorted { stack.removeArrangedSubview(item); item.removeFromSuperview() }
        for item in sorted { stack.addArrangedSubview(item) }
        locationBarInteraction?.configure(locationBarButtons(), ejectablePaths: Set(ejectableStorageLocations.keys))
        updateActiveLocationHighlight()
    }

    private func localLocationSymbol(for path: String, kind: HostFileSystem.StorageKind?) -> (String, UIColor) {
        if path == "/" { return ("desktopcomputer", theme.secondaryText) }
        if path == HostFileSystem.homeDirectory.standardizedFileURL.path { return ("house.fill", .systemBlue) }
        if path == HostFileSystem.downloadsDirectory.standardizedFileURL.path { return ("arrow.down.circle.fill", .systemBlue) }
        if path == HostFileSystem.desktopDirectory.standardizedFileURL.path { return ("menubar.dock.rectangle", .systemTeal) }
        if path == HostFileSystem.homeDirectory.appendingPathComponent("Documents", isDirectory: true).standardizedFileURL.path {
            return ("doc.text.fill", .systemBlue)
        }
        switch kind {
        case .externalDrive: return ("externaldrive.fill", .systemOrange)
        case .networkShare: return ("externaldrive.connected.to.line.below", .systemIndigo)
        case .cloudStorage: return ("cloud.fill", .systemBlue)
        case nil: return path.hasPrefix("/Volumes/") ? ("externaldrive.fill", .systemOrange) : ("folder.fill", .systemBlue)
        }
    }

    private func decorateSymbolButton(_ button: UIButton, symbol: String, tint: UIColor) {
        let config = UIImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        guard let image = UIImage(systemName: symbol, withConfiguration: config)?.withTintColor(tint, renderingMode: .alwaysOriginal) else { return }
        button.setImage(image, for: .normal)
        button.imageEdgeInsets = UIEdgeInsets(top: 0, left: -3, bottom: 0, right: 3)
    }

    func updateActiveLocationHighlight() {
        guard storageLocationsStack != nil else { return }
        let activeLocationPath: String?
        if let onlinePath = activePane?.onlineBrowser?.locationPreferencePath {
            activeLocationPath = onlinePath
        } else if let currentURL = activePane?.currentDirectory?.url {
            activeLocationPath = currentURL.standardizedFileURL.path
        } else {
            activeLocationPath = nil
        }
        // Choose the most specific matching location pill (e.g. Downloads over Home over /).
        let buttons = locationBarButtons()
        var bestMatchPath: String?
        if let activeLocationPath {
            if buttons.contains(where: { $0.0 == activeLocationPath }) {
                bestMatchPath = activeLocationPath
            } else if activeLocationPath.hasPrefix("/") {
                bestMatchPath = buttons
                    .map(\.0)
                    .filter { candidate in
                        candidate.hasPrefix("/") && (
                            candidate == "/" ||
                            activeLocationPath == candidate ||
                            activeLocationPath.hasPrefix(candidate + "/")
                        )
                    }
                    .max(by: { $0.count < $1.count })
            }
        }
        let activeFill = darkMode ? UIColor(hex: "#1C3A5C") : UIColor(hex: "#DCEEFF")
        let activeBorder = darkMode ? UIColor(hex: "#5AA2F8") : UIColor(hex: "#2B7DE9")
        for (path, button) in buttons {
            let isActive = path == bestMatchPath
            button.backgroundColor = isActive ? activeFill : theme.buttonBackground
            button.layer.borderColor = (isActive ? activeBorder : theme.pathBorder).cgColor
            button.layer.borderWidth = isActive ? 1.5 : 1
            button.titleLabel?.font = .systemFont(ofSize: 11, weight: isActive ? .semibold : .medium)
        }
    }

    private func hideLocationFromBar(_ path: String) {
        var preferences = DesktopLocationPreferences.load()
        if let index = preferences.firstIndex(where: { $0.path == path }) {
            preferences[index].enabled = false
            preferences[index].visibilityConfigured = true
        } else {
            let label = locationBarButtons().first(where: { $0.0 == path })?.1.currentTitle ?? URL(fileURLWithPath: path).lastPathComponent
            preferences.append(DesktopLocationPreference(path: path, name: label, enabled: false, custom: false, visibilityConfigured: true))
        }
        DesktopLocationPreferences.save(preferences)
        lastLocationsFingerprint = nil
        renderStorageLocationsBar(discoveredLocations: lastDiscoveredLocations)
    }

    private func showCloudCapacity(_ path: String) {
        guard presentedViewController == nil else { return }
        let profile = CloudConnection.load().first { $0.locationPath == path }
        guard profile != nil || path == DesktopLocationPreferences.oneDriveOnlinePath else { return }
        let name = profile?.name ?? "OneDrive"
        let alert = UIAlertController(title: L10n.get("cloud_properties") + " · " + String(name.prefix(80)),
                                      message: L10n.get("connection_state_checking"), preferredStyle: .alert)
        let work = Task { @MainActor [weak alert] in
            let quota: CloudCapacity?
            do {
                if let profile {
                    let result = try await CloudFileClient.browserClient(profile).capacity()
                    guard CloudConnection.load().contains(profile) else { throw CloudConnection.failure("cloud_config_changed") }
                    quota = result
                } else {
                    let id = UserDefaults.commander.string(forKey: "OneDriveApplicationClientID") ??
                        (Bundle.main.object(forInfoDictionaryKey: "OneDriveClientID") as? String ?? "")
                    guard OneDriveClient.validClientID(id) else { throw CloudConnection.failure("cloud_invalid") }
                    quota = try await OneDriveClient.browserClient(clientID: id).capacity()
                }
            } catch { quota = nil }
            guard !Task.isCancelled else { return }
            let missing = L10n.get("connection_state_unavailable")
            func display(_ size: Int64?) -> String {
                size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? missing
            }
            alert?.message = [L10n.get("properties_available") + " · " + display(quota?.free),
                              L10n.get("cloud_used") + " · " + display(quota?.used),
                              L10n.get("properties_capacity") + " · " + display(quota?.total)].joined(separator: "\n")
        }
        alert.addAction(UIAlertAction(title: L10n.get("ok"), style: .cancel) { _ in work.cancel() })
        present(alert, animated: true)
    }

    private func openLocationFromBar(_ path: String, inOtherPane: Bool, newTab: Bool) {
        let targetPane: CommanderPane? = inOtherPane ? (inactivePane ?? rightPane ?? leftPane) : (activePane ?? leftPane)
        guard let targetPane else { return }
        if inOtherPane { activePane = targetPane }
        if path == DesktopLocationPreferences.oneDriveOnlinePath {
            openOneDriveOnline()
            return
        }
        if path.hasPrefix("cloud://"), let cloud = CloudConnection.load().first(where: { $0.locationPath == path }) {
            openCloudConnection(cloud)
            return
        }
        if path.hasPrefix("remote://"), let remote = RemoteConnection.load().first(where: { $0.locationPath == path }) {
            openRemoteConnection(remote)
            return
        }
        if path.hasPrefix("smb://"), let url = RemoteConnection.savedSMBLocationURL(path) {
            connectSMB(url)
            return
        }
        let preferences = DesktopLocationPreferences.load()
        let entry = preferences.first { $0.path == path }
        let url = entry.flatMap { locationBookmarkCache.url(for: $0) } ?? URL(fileURLWithPath: path, isDirectory: true)
        if let entry, entry.custom, entry.bookmark != nil {
            if !securityScopedURLs.contains(url), url.startAccessingSecurityScopedResource() {
                securityScopedURLs.append(url)
            }
        }
        if newTab, targetPane.onlineNavigation == nil {
            targetPane.openNewTab()
        }
        openLocation(url, in: targetPane)
    }

    private func pinActiveFolderToLocationsBar() {
        guard let pane = activePane ?? leftPane, pane.onlineNavigation == nil, !pane.isBrowsingOnlineArchive,
              let current = pane.currentDirectory, !current.isZipEntry(), !current.isZipArchive() else {
            showLocationSettings()
            return
        }
        let canonical = current.url.resolvingSymlinksInPath().standardizedFileURL
        var preferences = DesktopLocationPreferences.load()
        if let index = preferences.firstIndex(where: { $0.path == canonical.path }) {
            preferences[index].enabled = true
            preferences[index].visibilityConfigured = true
        } else {
            let name = canonical.lastPathComponent.isEmpty ? L10n.get("mac_location") : canonical.lastPathComponent
            let bookmark = try? canonical.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
            preferences.append(DesktopLocationPreference(path: canonical.path, name: name, enabled: true, custom: true, bookmark: bookmark))
        }
        DesktopLocationPreferences.save(preferences)
        lastLocationsFingerprint = nil
        renderStorageLocationsBar(discoveredLocations: lastDiscoveredLocations)
        updateGlobalStatus(L10n.get("location_pin_current") + ": " + canonical.lastPathComponent)
    }
    func connectedIPhonesLocationTitle(count: Int, preferences: [DesktopLocationPreference]) -> String? {
        guard count > 0 else { return nil }
        let preference = preferences.first { $0.path == DesktopLocationPreferences.connectedIPhonesPath }
        guard preference?.enabled != false else { return nil }
        let name = preference?.name ?? "iPhone"
        return count == 1 ? name : "\(name) (\(count))"
    }

    func openConnectedIPhones() {
        guard let bridge = DesktopBridge.shared else { return }
        usbDevicesChanged()
        guard !connectedIPhones.isEmpty else {
            updateGlobalStatus(L10n.get("location_disconnected"))
            return
        }
        bridge.openIPhoneMediaImporter { [weak self] opened in
            if !opened { self?.updateGlobalStatus(L10n.get("file_open_failed")) }
        }
    }
    func locationBarButtons() -> [(String, UIButton)] {
        (storageLocationsStack?.arrangedSubviews ?? []).compactMap { view in
            guard let button = locationBarButton(in: view), let identifier = button.accessibilityIdentifier, identifier.hasPrefix("Location-") else { return nil }
            let path = identifier == "Location-OneDriveOnline" ? DesktopLocationPreferences.oneDriveOnlinePath : String(identifier.dropFirst("Location-".count))
            return (path, button)
        }
    }
    private func locationBarButton(in view: UIView) -> UIButton? {
        (view as? UIStackView)?.arrangedSubviews.first as? UIButton ?? view as? UIButton
    }
    func reorderLocation(_ source: String, target: String, before: Bool) {
        let visible = locationBarButtons().map { path, button in
            let name = path == DesktopLocationPreferences.connectedIPhonesPath ? "iPhone" : button.currentTitle ?? path
            return DesktopLocationPreference(path: path, name: name, enabled: true, custom: false)
        }
        guard let reordered = DesktopLocationPreferences.reordered(DesktopLocationPreferences.load(), visible: visible,
                                                                 source: source, target: target, before: before) else { return }
        DesktopLocationPreferences.save(reordered); lastLocationsFingerprint = nil
        renderStorageLocationsBar(discoveredLocations: deferredLocations ?? lastDiscoveredLocations)
    }
    func decorateProviderButton(_ button: UIButton, provider: String) {
        guard let source = UIImage(named: provider) else { return }
        let size = CGSize(width: 18, height: 18)
        let icon = UIGraphicsImageRenderer(size: size).image { _ in source.draw(in: CGRect(origin: .zero, size: size)) }
        button.setImage(icon.withRenderingMode(.alwaysOriginal), for: .normal)
        button.imageEdgeInsets = UIEdgeInsets(top: 0, left: -3, bottom: 0, right: 3)
    }
}
#endif
