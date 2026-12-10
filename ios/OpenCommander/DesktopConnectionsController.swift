#if targetEnvironment(macCatalyst)
import UIKit

/// The desktop connections list stays open and follows mounted/unmounted
/// devices, rather than capturing one immutable action-sheet snapshot.
@MainActor final class DesktopConnectionsController: UITableViewController, UISearchBarDelegate {
    private enum Section: Int, CaseIterable {
        case onlineAccounts, syncedFolders, volumes, unmountedVolumes, ntfs, servers, applications
    }

    private enum OnlineRow {
        case oneDrive, addICloud, saved(CloudConnection)
    }

    private enum ServerRow {
        case connectNew
        case smb(DesktopLocationPreference, URL)
        case mounted(HostFileSystem.StorageLocation, DesktopLocationPreference?)
        case remote(RemoteConnection)
    }

    private enum ConnectionState: String {
        case checking, active, repair, unavailable, mounted, disconnected

        var label: String { L10n.get("connection_state_" + rawValue) }
        var color: UIColor {
            switch self {
            case .active, .mounted: return .systemGreen
            case .repair: return .systemOrange
            case .unavailable: return .systemRed
            case .checking, .disconnected: return .secondaryLabel
            }
        }
    }

    private let bridge: DesktopBridgeProtocol
    private var connectionStates: [String: ConnectionState] = [:]
    private var connectionCheck: Task<Void, Never>?
    var failedSMBLocations = Set<URL>()
    private var locations: [HostFileSystem.StorageLocation] = []
    private var syncedFolders: [HostFileSystem.StorageLocation] { locations.filter { $0.kind == .cloudStorage } }
    private var volumes: [HostFileSystem.StorageLocation] { locations.filter { $0.kind == .externalDrive } }
    private var volumeMetadata: [String: String] = [:]
    private var unmounted: [[String: String]] = []
    private var applications: [[String: String]] = []
    private var iPhoneTitle: String?
    private var ejectable = Set<String>()
    private var timer: Timer?
    private var generation = 0
    private var mountedRefreshPending = false
    private var unmountedRefreshPending = false
    private var changingVolume = false
    private var operationNotice: String?
    private var discoveryError: NSError?
    private let status = UILabel()
    private let activity = UIActivityIndicatorView(style: .medium)
    private let searchBar = UISearchBar()
    private var filterText = ""
    private var keyboardSelection: IndexPath?

    var openLocationRequested: ((URL) -> Void)?
    var openLocationInOtherPaneRequested: ((URL) -> Void)?
    var iPhoneLocationTitle: ((Int) -> String?)?
    var openIPhonesRequested: (() -> Void)?
    var connectRequested: (() -> Void)?
    var oneDriveSignInRequested: (() -> Void)?
    var openOneDriveRequested: (() -> Void)?
    var openCloudRequested: ((CloudConnection) -> Void)?
    var openCloudInOtherPaneRequested: ((CloudConnection) -> Void)?
    var openRemoteRequested: ((RemoteConnection) -> Void)?
    var openRemoteInOtherPaneRequested: ((RemoteConnection) -> Void)?
    var openSMBRequested: ((URL) -> Void)?
    var cloudRepairRequested: ((CloudConnection) -> Void)?
    var remoteRepairRequested: ((RemoteConnection) -> Void)?
    var removeCloudRequested: ((CloudConnection) -> Bool)?
    var removeRemoteRequested: ((RemoteConnection) -> Bool)?
    var removeSMBRequested: ((String) -> Void)?
    var addCloudRequested: ((String, String, Bool) -> Void)?
    private var onlineConnections = CloudConnection.load()
    private var serverConnections = RemoteConnection.load()
    private var smbConnections: [(DesktopLocationPreference, URL)] = []
    var applicationRequested: ((URL) -> Void)?
    var volumesChanged: (() -> Void)?
    var ejectRefusal: (([URL]) -> String?)?

    private var isFiltering: Bool { !filterText.isEmpty }
    private func matchesFilter(_ fields: String?...) -> Bool {
        guard isFiltering else { return true }
        let query = filterText.lowercased()
        return fields.compactMap { $0?.lowercased() }.contains { $0.contains(query) }
    }

    private var onlineRows: [OnlineRow] {
        var rows: [OnlineRow] = [.oneDrive]
        if addCloudRequested != nil, !onlineConnections.contains(where: { $0.kind == "iclouddrive" }) {
            rows.append(.addICloud)
        }
        rows += onlineConnections.map(OnlineRow.saved)
        guard isFiltering else { return rows }
        return rows.filter { row in
            switch row {
            case .oneDrive: return matchesFilter("OneDrive online", L10n.get("connect"), L10n.get("cloud_sign_in_again"))
            case .addICloud: return matchesFilter("iCloud Drive online", "iCloud", L10n.get("connect"))
            case .saved(let c): return matchesFilter(c.name, c.providerDisplayName, c.kind, c.root)
            }
        }
    }

    private var filteredSyncedFolders: [HostFileSystem.StorageLocation] {
        guard isFiltering else { return syncedFolders }
        return syncedFolders.filter { matchesFilter($0.displayName, $0.url.path, $0.externalProvider) }
    }

    private var filteredVolumes: [HostFileSystem.StorageLocation] {
        guard isFiltering else { return volumes }
        return volumes.filter { matchesFilter($0.displayName, $0.url.path, volumeMetadata[$0.url.path]) }
    }

    private var showFilteredIPhone: Bool {
        guard let iPhoneTitle else { return false }
        return matchesFilter(iPhoneTitle, L10n.get("import_photos_videos"))
    }

    private var filteredUnmounted: [[String: String]] {
        guard isFiltering else { return unmounted }
        return unmounted.filter { matchesFilter($0["name"], $0["identifier"]) }
    }

    private var serverEntries: [ServerRow] {
        let mountedShares = locations.filter { $0.kind == .networkShare }
        var saved = smbConnections
        let mountedRows: [ServerRow] = mountedShares.map { location in
            guard let source = location.smbShareURL,
                  let index = saved.firstIndex(where: { RemoteConnection.matchesSavedSMBShareRoot(source, requested: $0.1) }),
                  mountedShares.filter({ $0.smbShareURL.map { RemoteConnection.matchesSMBMount($0, requested: source) } == true }).count == 1 else {
                return .mounted(location, nil)
            }
            return .mounted(location, saved.remove(at: index).0)
        }
        return mountedRows + saved.map { .smb($0.0, $0.1) } + serverConnections.map(ServerRow.remote)
    }

    private var serverRows: [ServerRow] {
        let rows: [ServerRow] = [.connectNew] + serverEntries
        guard isFiltering else { return rows }
        return rows.filter { row in
            switch row {
            case .connectNew: return matchesFilter(L10n.get("connect_to_server"), "SMB")
            case .smb(let pref, let url): return matchesFilter(pref.name, url.absoluteString, "SMB")
            case .mounted(let place, let pref):
                return matchesFilter(pref?.name, place.displayName, place.url.path, place.smbShareURL?.absoluteString, volumeMetadata[place.url.path])
            case .remote(let r): return matchesFilter(r.name, r.displayAddress, r.scheme)
            }
        }
    }

    private var filteredApplications: [[String: String]] {
        guard isFiltering else { return applications }
        return applications.filter { matchesFilter($0["name"], $0["path"]) }
    }

    private var showNTFSRow: Bool {
        matchesFilter("NTFS", L10n.get("ntfs_automatic_write_settings"), L10n.get("ntfs_automatic_write_hint"))
    }

    init(bridge: DesktopBridgeProtocol) { self.bridge = bridge; super.init(style: .insetGrouped) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var canBecomeFirstResponder: Bool { true }
    override var keyCommands: [UIKeyCommand]? {
        guard presentedViewController == nil else { return [] }
        func key(_ input: String, _ modifiers: UIKeyModifierFlags = [], _ action: Selector) -> UIKeyCommand {
            let command = UIKeyCommand(input: input, modifierFlags: modifiers, action: action)
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
        if searchBar.isFirstResponder {
            return [key(UIKeyCommand.inputEscape, [], #selector(endSearch))]
        }
        return [
            key(UIKeyCommand.inputEscape, [], #selector(close)),
            key("r", .command, #selector(refreshList)),
            key("k", .command, #selector(triggerConnectServer)),
            key("f", .command, #selector(focusSearch)),
            key(UIKeyCommand.inputDownArrow, [], #selector(nextRow)),
            key(UIKeyCommand.inputUpArrow, [], #selector(previousRow)),
            key("\r", [], #selector(activateSelectedRow))
        ]
    }
    @objc private func triggerConnectServer() { connectRequested?() }
    @objc private func focusSearch() { searchBar.becomeFirstResponder() }
    @objc private func endSearch() {
        if !filterText.isEmpty {
            filterText = ""
            searchBar.text = ""
            keyboardSelection = nil
            tableView.reloadData()
        }
        searchBar.resignFirstResponder()
        becomeFirstResponder()
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        filterText = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        keyboardSelection = nil
        tableView.reloadData()
    }
    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
        becomeFirstResponder()
    }

    private var visibleIndexPaths: [IndexPath] {
        var result: [IndexPath] = []
        for s in 0..<numberOfSections(in: tableView) {
            for r in 0..<tableView(tableView, numberOfRowsInSection: s) {
                result.append(IndexPath(row: r, section: s))
            }
        }
        return result
    }
    private func moveSelection(_ delta: Int) {
        let rows = visibleIndexPaths
        guard !rows.isEmpty else { return }
        let next = keyboardSelection.flatMap { rows.firstIndex(of: $0) }.map { ($0 + delta + rows.count) % rows.count }
            ?? (delta > 0 ? 0 : rows.count - 1)
        keyboardSelection = rows[next]
        tableView.selectRow(at: rows[next], animated: false, scrollPosition: .middle)
    }
    @objc private func nextRow() { moveSelection(1) }
    @objc private func previousRow() { moveSelection(-1) }
    @objc private func activateSelectedRow() {
        guard let indexPath = keyboardSelection, visibleIndexPaths.contains(indexPath) else {
            moveSelection(1)
            return
        }
        tableView(tableView, didSelectRowAt: indexPath)
    }

    private func makeAddConnectionMenu() -> UIMenu? {
        guard addCloudRequested != nil || connectRequested != nil else { return nil }
        var sections: [UIMenuElement] = []
        if let addCloud = addCloudRequested {
            let cloudActions = CloudSetupPanel.addConnectionActions(addCloud, connectOneDrive: oneDriveSignInRequested)
            sections.append(UIMenu(title: L10n.get("location_group_cloud"), options: .displayInline, children: cloudActions))
        }
        if let connect = connectRequested {
            let action = UIAction(title: L10n.get("connect_to_server"), image: UIImage(systemName: "server.rack")) { _ in connect() }
            sections.append(UIMenu(title: L10n.get("location_group_server"), options: .displayInline, children: [action]))
        }
        return sections.isEmpty ? nil : UIMenu(title: L10n.get("connections_add"), children: sections)
    }

    private static func providerImage(named name: String?) -> UIImage? {
        guard let name, let source = UIImage(named: name) else { return nil }
        let size = CGSize(width: 22, height: 22)
        return UIGraphicsImageRenderer(size: size).image { _ in
            source.draw(in: CGRect(origin: .zero, size: size))
        }.withRenderingMode(.alwaysOriginal)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L10n.get("connections")
        preferredContentSize = CGSize(width: 660, height: 580)
        tableView.accessibilityIdentifier = "ConnectionsList"
        NotificationCenter.default.addObserver(self, selector: #selector(refreshIPhones),
            name: .commanderUSBDevicesChanged, object: nil)
        let refreshButton = UIBarButtonItem(title: L10n.get("refresh"), style: .plain, target: self, action: #selector(refreshList))
        refreshButton.accessibilityIdentifier = "ConnectionsRefresh"
        navigationItem.leftBarButtonItem = refreshButton
        let doneButton = UIBarButtonItem(title: L10n.get("settings_done"), style: .done, target: self, action: #selector(close))
        doneButton.accessibilityIdentifier = "ConnectionsClose"
        navigationItem.rightBarButtonItem = doneButton
        refreshControl = UIRefreshControl()
        refreshControl?.addTarget(self, action: #selector(refreshList), for: .valueChanged)

        status.numberOfLines = 0; status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabel; status.accessibilityIdentifier = "ConnectionsStatus"
        status.text = L10n.get("connections_loading")
        activity.hidesWhenStopped = true

        searchBar.delegate = self
        searchBar.searchBarStyle = .minimal
        searchBar.placeholder = L10n.get("connections_search_placeholder")
        searchBar.accessibilityIdentifier = "ConnectionsSearch"

        let statusRow = UIStackView(arrangedSubviews: [activity, status])
        statusRow.spacing = 8; statusRow.alignment = .center

        let topRow = UIStackView()
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.spacing = 10
        if let addMenu = makeAddConnectionMenu() {
            var configuration = UIButton.Configuration.tinted()
            configuration.title = L10n.get("connections_add")
            configuration.image = UIImage(systemName: "plus")
            configuration.imagePadding = 6
            configuration.cornerStyle = .medium
            let add = UIButton(configuration: configuration)
            add.accessibilityIdentifier = "ConnectionsAdd"
            add.menu = addMenu; add.showsMenuAsPrimaryAction = true
            add.setContentHuggingPriority(.required, for: .horizontal)
            topRow.addArrangedSubview(add)
        }
        topRow.addArrangedSubview(statusRow)

        let headerStack = UIStackView(arrangedSubviews: [topRow, searchBar])
        headerStack.axis = .vertical
        headerStack.spacing = 6
        let header = UIView(frame: CGRect(x: 0, y: 0, width: 660, height: 108))
        headerStack.frame = header.bounds.insetBy(dx: 16, dy: 8)
        headerStack.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        header.addSubview(headerStack)
        tableView.tableHeaderView = header
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        refreshList()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshVolumesAndProfiles() }
        }
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        timer?.invalidate(); timer = nil
        connectionCheck?.cancel()
        connectionCheck = nil
        invalidateRefresh()
    }
    @objc private func close() { dismiss(animated: true) }
    private func invalidateRefresh() {
        generation += 1
        mountedRefreshPending = false
        unmountedRefreshPending = false
    }
    private func updateIdleStatus() {
        let driveCount = volumes.count + (iPhoneTitle == nil ? 0 : 1)
        let onlineCount = onlineConnections.count + syncedFolders.count
        let serverCount = serverEntries.count
        let summary = String(format: L10n.get("connections_summary"), driveCount, onlineCount, serverCount)
        status.text = discoveryError.map { HistoryFailure($0).message } ?? operationNotice ?? summary
    }
    private func endRefreshingIfReady() {
        guard !mountedRefreshPending, !unmountedRefreshPending else { return }
        refreshControl?.endRefreshing()
        if !changingVolume { activity.stopAnimating() }
        updateIdleStatus()
    }
    private nonisolated static func describeVolume(_ url: URL, freeFormat: String, readOnlyLabel: String) -> String {
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeIsReadOnlyKey, .volumeLocalizedFormatDescriptionKey]) else {
            return url.path
        }
        var parts = [url.path]
        if let format = values.volumeLocalizedFormatDescription?.trimmingCharacters(in: .whitespacesAndNewlines), !format.isEmpty {
            parts.append(format)
        }
        if let free = values.volumeAvailableCapacity, free >= 0 {
            let formatted = ByteCountFormatter.string(fromByteCount: Int64(free), countStyle: .file)
            parts.append(String(format: freeFormat, formatted))
        }
        if values.volumeIsReadOnly == true {
            parts.append(readOnlyLabel)
        }
        return parts.joined(separator: " · ")
    }
    private static func loadSavedSMBConnections() -> [(DesktopLocationPreference, URL)] {
        DesktopLocationPreferences.load().compactMap { entry in
            guard entry.path.hasPrefix("smb://"),
                  let url = RemoteConnection.savedSMBLocationURL(entry.path) else { return nil }
            return (entry, url)
        }
    }
    @objc private func refreshList() {
        refreshVolumesAndProfiles()
        checkConnections()
    }

    private func checkConnections() {
        guard connectionCheck == nil else { return }
        let oneDriveID = UserDefaults.commander.string(forKey: "OneDriveApplicationClientID")
            ?? Bundle.main.object(forInfoDictionaryKey: "OneDriveClientID") as? String ?? ""
        let checks: [(key: String, make: @MainActor () -> any CommanderOnlineClient)] =
            (OneDriveClient.validClientID(oneDriveID) ? [("onedrive", { OneDriveClient.browserClient(clientID: oneDriveID) })] : [])
            + onlineConnections.map { profile in ("cloud:" + profile.id, { CloudFileClient.browserClient(profile) }) }
            + serverConnections.map { profile in ("remote:" + profile.id, { RemoteFileClient(profile) }) }
        connectionStates = Dictionary(checks.map { ($0.key, .checking) }, uniquingKeysWith: { first, _ in first })
        tableView.reloadData()
        connectionCheck = Task { @MainActor [weak self] in
            for check in checks {
                guard !Task.isCancelled else { return }
                let outcome: ConnectionState
                do {
                    let client = check.make()
                    let online = !(client is RemoteFileClient)
                    try await DirectoryReadDeadline.read(within: online ? 32 : 12) {
                        if online { _ = try await client.freshNavigationChildren(of: nil) }
                        else { _ = try await client.children(of: nil) }
                    }
                    outcome = .active
                } catch {
                    let failure = HistoryFailure(error)
                    switch failure.providerKey {
                    case "remote_auth_failed", "remote_host_key_changed", "remote_host_key_unverified", "remote_tls_failed":
                        outcome = .repair
                    default: outcome = failure.accountAction == nil ? .unavailable : .repair
                    }
                }
                guard !Task.isCancelled, let self else { return }
                self.connectionStates[check.key] = outcome
                self.tableView.reloadData()
            }
            self?.connectionCheck = nil
        }
    }

    private func showState(_ state: ConnectionState, detail: String? = nil, in cell: UITableViewCell) {
        cell.detailTextLabel?.text = [state.label, detail].compactMap { $0 }.joined(separator: " · ")
        cell.detailTextLabel?.textColor = state.color
        cell.detailTextLabel?.numberOfLines = 2
    }

    private func refreshVolumesAndProfiles() {
        refreshIPhones()
        let latestCloud = CloudConnection.load()
        let latestServers = RemoteConnection.load()
        let latestSMB = Self.loadSavedSMBConnections()
        let smbChanged = latestSMB.map { $0.0.path + "\0" + $0.0.name } != smbConnections.map { $0.0.path + "\0" + $0.0.name }
        if latestCloud != onlineConnections || latestServers != serverConnections || smbChanged {
            onlineConnections = latestCloud
            serverConnections = latestServers
            smbConnections = latestSMB
            connectionCheck?.cancel()
            connectionCheck = nil
            checkConnections()
            tableView.reloadData()
            if !mountedRefreshPending && !unmountedRefreshPending { updateIdleStatus() }
        }
        guard !changingVolume else { refreshControl?.endRefreshing(); return }
        let revision = generation
        if !mountedRefreshPending {
            mountedRefreshPending = true
            let freeFormat = L10n.get("volume_free_space")
            let readOnlyLabel = L10n.get("volume_read_only")
            DispatchQueue.global(qos: .utility).async { [weak self, bridge] in
                let places = HostFileSystem.availableStorageLocations().filter(\.visibleByDefault)
                let paths = Set(places.filter { $0.kind != .cloudStorage && bridge.isEjectableVolume($0.url) }.map { $0.url.path })
                let apps = bridge.installedCloudApplications()
                var meta: [String: String] = [:]
                for place in places where place.kind != .cloudStorage {
                    meta[place.url.path] = Self.describeVolume(place.url, freeFormat: freeFormat, readOnlyLabel: readOnlyLabel)
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == revision else { return }
                    self.mountedRefreshPending = false
                    let old = self.signature()
                    self.locations = places; self.ejectable = paths
                    self.applications = apps; self.volumeMetadata = meta
                    if old != self.signature() { self.tableView.reloadData() }
                    self.endRefreshingIfReady()
                }
            }
        }
        if !unmountedRefreshPending {
            unmountedRefreshPending = true
            bridge.unmountedVolumes { [weak self] devices, error in
                guard let self, self.generation == revision else { return }
                self.unmountedRefreshPending = false
                let old = self.signature()
                self.unmounted = devices
                self.discoveryError = error
                if old != self.signature() { self.tableView.reloadData() }
                self.endRefreshingIfReady()
            }
        }
    }
    @objc private func refreshIPhones() {
        let title = iPhoneLocationTitle?(bridge.connectedIPhones().count)
        guard title != iPhoneTitle else { return }
        iPhoneTitle = title
        tableView.reloadData()
        if !mountedRefreshPending && !unmountedRefreshPending { updateIdleStatus() }
    }
    private var iPhoneRowCount: Int { showFilteredIPhone ? 1 : 0 }

    private func signature() -> [String] {
        var values: [String] = []
        for place in locations {
            values.append(["place", place.displayName, place.url.path, volumeMetadata[place.url.path] ?? "", String(ejectable.contains(place.url.path)), place.smbShareURL?.absoluteString ?? ""].joined(separator: "\0"))
        }
        for device in unmounted { values.append(["unmounted", device["identifier"] ?? "", device["name"] ?? ""].joined(separator: "\0")) }
        for app in applications { values.append(["app", app["name"] ?? "", app["path"] ?? ""].joined(separator: "\0")) }
        for cloud in onlineConnections { values.append(["cloud", cloud.id, cloud.name, cloud.kind, cloud.root].joined(separator: "\0")) }
        for server in serverConnections { values.append(["server", server.id, server.name, server.displayAddress].joined(separator: "\0")) }
        for smb in smbConnections { values.append(["smb", smb.0.path, smb.0.name].joined(separator: "\0")) }
        return values
    }
    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section.allCases[section] {
        case .onlineAccounts: return onlineRows.count
        case .syncedFolders: return filteredSyncedFolders.count
        case .volumes: return filteredVolumes.count + iPhoneRowCount
        case .unmountedVolumes: return filteredUnmounted.count
        case .servers: return serverRows.count
        case .applications: return filteredApplications.count
        case .ntfs: return showNTFSRow ? 1 : 0
        }
    }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section.allCases[section] {
        case .onlineAccounts: return onlineRows.isEmpty ? nil : L10n.get("cloud_online_accounts")
        case .syncedFolders: return filteredSyncedFolders.isEmpty ? nil : L10n.get("connections_synced_folders")
        case .volumes: return filteredVolumes.isEmpty && !showFilteredIPhone ? nil : L10n.get("drives")
        case .unmountedVolumes: return filteredUnmounted.isEmpty ? nil : L10n.get("mount_volume")
        case .servers: return serverRows.isEmpty ? nil : L10n.get("connections_servers")
        case .applications: return filteredApplications.isEmpty ? nil : L10n.get("cloud_setup")
        case .ntfs: return showNTFSRow ? "NTFS" : nil
        }
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.accessoryType = .disclosureIndicator
        switch Section.allCases[indexPath.section] {
        case .syncedFolders:
            let place = filteredSyncedFolders[indexPath.row]
            cell.textLabel?.text = place.displayName
            cell.detailTextLabel?.text = place.url.path
            cell.detailTextLabel?.numberOfLines = 2
            let providerIcon = CloudConnection.iconName(for: place.externalProvider ?? "")
                ?? ["OneDrive": "ProviderOneDrive", "Google Drive": "ProviderDrive", "Dropbox": "ProviderDropbox"][HostFileSystem.cloudClientName(for: place.url) ?? ""]
                ?? (place.url.path.contains("com~apple~CloudDocs") ? "ProviderICloud" : nil)
            if let image = Self.providerImage(named: providerIcon) {
                cell.imageView?.image = image
            } else {
                cell.imageView?.image = UIImage(systemName: "folder.fill")
                cell.imageView?.tintColor = .systemBlue
            }
            cell.accessibilityIdentifier = "ConnectionPlace-" + place.url.path
        case .volumes:
            if indexPath.row == 0, showFilteredIPhone, let iPhoneTitle {
                cell.textLabel?.text = iPhoneTitle
                cell.detailTextLabel?.text = L10n.get("import_photos_videos")
                cell.imageView?.image = UIImage(systemName: "iphone")
                cell.imageView?.tintColor = .systemBlue
                cell.accessibilityIdentifier = "Connection-iPhone"
                cell.isUserInteractionEnabled = !changingVolume
                return cell
            }
            let place = filteredVolumes[indexPath.row - iPhoneRowCount]
            configureMountedCell(cell, place: place)
        case .unmountedVolumes:
            let device = filteredUnmounted[indexPath.row]
            cell.textLabel?.text = L10n.get("mount_volume") + ": " + (device["name"] ?? "")
            cell.detailTextLabel?.text = device["identifier"]
            cell.imageView?.image = UIImage(systemName: "externaldrive.badge.plus")
            cell.imageView?.tintColor = .systemGreen
            cell.accessibilityIdentifier = device["identifier"].map { "ConnectionMount-" + $0 }
        case .servers:
            switch serverRows[indexPath.row] {
            case .connectNew:
                cell.textLabel?.text = L10n.get("connect_to_server")
                cell.imageView?.image = UIImage(systemName: "network")
                cell.imageView?.tintColor = .systemBlue
            case .mounted(let place, let pref):
                configureMountedCell(cell, place: place, saved: pref)
            case .smb(let pref, let url):
                cell.textLabel?.text = pref.name
                let mounted = locations.contains { $0.smbShareURL.map { RemoteConnection.matchesSMBMount($0, requested: url) } == true }
                let state: ConnectionState = mounted ? .mounted : failedSMBLocations.contains(url) ? .unavailable : .disconnected
                showState(state, detail: url.absoluteString, in: cell)
                cell.imageView?.image = UIImage(systemName: "externaldrive.connected.to.line.below")
                cell.imageView?.tintColor = .systemIndigo
                cell.accessibilityIdentifier = "ConnectionSMB-" + pref.path
            case .remote(let connection):
                cell.textLabel?.text = connection.name
                showState(connectionStates["remote:" + connection.id] ?? .checking, detail: connection.displayAddress, in: cell)
                let iconName = connection.scheme == "sftp" ? "ProviderSFTP" : "ProviderFTP"
                if let image = Self.providerImage(named: iconName) {
                    cell.imageView?.image = image
                } else {
                    cell.imageView?.image = UIImage(systemName: "server.rack")
                    cell.imageView?.tintColor = .systemIndigo
                }
                let repair = UIButton(type: .system)
                repair.setImage(UIImage(systemName: "gearshape"), for: .normal)
                repair.frame.size = CGSize(width: 38, height: 38)
                repair.accessibilityLabel = L10n.get("cloud_repair_connection") + ": " + connection.name
                repair.accessibilityIdentifier = "ConnectionsRemoteRepair-" + connection.id
                repair.addAction(UIAction { [weak self] _ in self?.remoteRepairRequested?(connection) }, for: .touchUpInside)
                cell.accessoryView = repair
            }
        case .onlineAccounts:
            switch onlineRows[indexPath.row] {
            case .oneDrive:
                cell.textLabel?.text = "OneDrive online"
                showState(connectionStates["onedrive"] ?? .disconnected, in: cell)
                cell.imageView?.image = Self.providerImage(named: "ProviderOneDrive") ?? UIImage(systemName: "cloud.fill")
                cell.imageView?.tintColor = .systemBlue
                cell.accessibilityIdentifier = "ConnectionsOneDriveSignIn"
            case .addICloud:
                cell.textLabel?.text = "iCloud Drive online"
                showState(.disconnected, detail: L10n.get("connect"), in: cell)
                cell.imageView?.image = Self.providerImage(named: "ProviderICloud") ?? UIImage(systemName: "plus.icloud")
                cell.imageView?.tintColor = .systemBlue
                cell.accessibilityIdentifier = "ConnectionsICloudSignIn"
            case .saved(let connection):
                cell.textLabel?.text = connection.name
                showState(connectionStates["cloud:" + connection.id] ?? .checking, detail: connection.readableSubtitle, in: cell)
                if let image = Self.providerImage(named: connection.providerIconName) {
                    cell.imageView?.image = image
                } else {
                    cell.imageView?.image = UIImage(systemName: "cloud.fill")
                    cell.imageView?.tintColor = .systemBlue
                }
                let repair = UIButton(type: .system)
                repair.setImage(UIImage(systemName: "wrench.and.screwdriver"), for: .normal)
                repair.frame.size = CGSize(width: 38, height: 38)
                repair.accessibilityLabel = L10n.get("cloud_repair_connection") + ": " + connection.name
                repair.accessibilityIdentifier = "ConnectionsCloudRepair-" + connection.id
                repair.addAction(UIAction { [weak self] _ in self?.cloudRepairRequested?(connection) }, for: .touchUpInside)
                cell.accessoryView = repair
            }
            cell.detailTextLabel?.numberOfLines = 0
        case .ntfs:
            cell.textLabel?.text = L10n.get("ntfs_automatic_write_settings")
            cell.textLabel?.numberOfLines = 0
            cell.detailTextLabel?.text = L10n.get("ntfs_automatic_write_hint")
            cell.detailTextLabel?.numberOfLines = 0
            cell.imageView?.image = UIImage(systemName: "externaldrive.badge.checkmark")
            cell.imageView?.tintColor = .systemTeal
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityIdentifier = "NTFSAutomaticWriteSettings"
        case .applications:
            cell.textLabel?.text = filteredApplications[indexPath.row]["name"]
            cell.detailTextLabel?.text = L10n.get("cloud_setup")
            cell.imageView?.image = UIImage(systemName: "app.badge")
            cell.imageView?.tintColor = .systemBlue
        }
        cell.isUserInteractionEnabled = !changingVolume
        return cell
    }

    private func configureMountedCell(_ cell: UITableViewCell, place: HostFileSystem.StorageLocation,
                                      saved: DesktopLocationPreference? = nil) {
        let displayName = saved?.name ?? place.displayName
        let path = place.url.path
        let canEject = ejectable.contains(path)
        let isNetwork = place.kind == .networkShare
        cell.textLabel?.text = displayName
        cell.detailTextLabel?.text = place.smbShareURL?.absoluteString ?? volumeMetadata[path] ?? path
        cell.detailTextLabel?.numberOfLines = 2
        if isNetwork { showState(.mounted, detail: cell.detailTextLabel?.text, in: cell) }
        cell.imageView?.image = UIImage(systemName: isNetwork ? "externaldrive.connected.to.line.below" : canEject ? "externaldrive.fill" : "internaldrive.fill")
        cell.imageView?.tintColor = isNetwork ? .systemIndigo : canEject ? .systemOrange : .secondaryLabel
        cell.accessibilityIdentifier = isNetwork ? "ConnectionMountedServer-" + path : "ConnectionPlace-" + path
        if canEject {
            let button = UIButton(type: .system)
            button.setImage(UIImage(systemName: "eject.fill"), for: .normal)
            button.frame.size = CGSize(width: 40, height: 40)
            button.isEnabled = !changingVolume
            button.accessibilityLabel = L10n.get("eject_volume") + ": " + displayName
            cell.accessibilityCustomActions = [UIAccessibilityCustomAction(name: L10n.get("eject_volume")) { [weak self] _ in
                self?.eject(place.url)
                return true
            }]
            button.addAction(UIAction { [weak self] _ in self?.eject(place.url) }, for: .touchUpInside)
            cell.accessoryView = button
        }
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard !changingVolume else { return nil }
        switch Section.allCases[indexPath.section] {
        case .syncedFolders:
            let place = filteredSyncedFolders[indexPath.row]
            return makeLocationContextMenu(url: place.url, ejectable: false)
        case .volumes:
            guard !(indexPath.row == 0 && showFilteredIPhone) else { return nil }
            let place = filteredVolumes[indexPath.row - iPhoneRowCount]
            return makeLocationContextMenu(url: place.url, ejectable: ejectable.contains(place.url.path))
        case .onlineAccounts:
            guard case .saved(let connection) = onlineRows[indexPath.row] else { return nil }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                guard let self else { return nil }
                var items: [UIMenuElement] = [
                    UIAction(title: L10n.get("connections_open"), image: UIImage(systemName: "folder")) { [weak self] _ in
                        self?.openCloudRequested?(connection)
                    }
                ]
                if let openOther = self.openCloudInOtherPaneRequested {
                    items.append(UIAction(title: L10n.get("location_open_other_pane"), image: UIImage(systemName: "rectangle.split.2x1")) { _ in
                        openOther(connection)
                    })
                }
                items.append(UIAction(title: L10n.get("cloud_repair_connection"), image: UIImage(systemName: "wrench.and.screwdriver")) { [weak self] _ in
                    self?.cloudRepairRequested?(connection)
                })
                if self.removeCloudRequested != nil {
                    items.append(UIAction(title: L10n.get("media_disconnect"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                        self?.confirmDisconnect(title: connection.name) {
                            if self?.removeCloudRequested?(connection) == true { self?.refreshList() }
                        }
                    })
                }
                return UIMenu(children: items)
            }
        case .servers:
            switch serverRows[indexPath.row] {
            case .connectNew: return nil
            case .mounted(let place, let pref):
                return makeLocationContextMenu(url: place.url, ejectable: ejectable.contains(place.url.path), saved: pref)
            case .smb(let pref, let url):
                return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                    guard let self else { return nil }
                    var items: [UIMenuElement] = [
                        UIAction(title: L10n.get("connect"), image: UIImage(systemName: "network")) { [weak self] _ in
                            self?.openSMBRequested?(url)
                        }
                    ]
                    if self.removeSMBRequested != nil {
                        items.append(UIAction(title: L10n.get("location_remove"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                            self?.confirmDisconnect(title: pref.name) {
                                self?.removeSMBRequested?(pref.path)
                                self?.refreshList()
                            }
                        })
                    }
                    return UIMenu(children: items)
                }
            case .remote(let connection):
                return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                    guard let self else { return nil }
                    var items: [UIMenuElement] = [
                        UIAction(title: L10n.get("connections_open"), image: UIImage(systemName: "folder")) { [weak self] _ in
                            self?.openRemoteRequested?(connection)
                        }
                    ]
                    if let openOther = self.openRemoteInOtherPaneRequested {
                        items.append(UIAction(title: L10n.get("location_open_other_pane"), image: UIImage(systemName: "rectangle.split.2x1")) { _ in
                            openOther(connection)
                        })
                    }
                    items.append(UIAction(title: L10n.get("cloud_repair_connection"), image: UIImage(systemName: "gearshape")) { [weak self] _ in
                        self?.remoteRepairRequested?(connection)
                    })
                    if self.removeRemoteRequested != nil {
                        items.append(UIAction(title: L10n.get("media_disconnect"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                            self?.confirmDisconnect(title: connection.name) {
                                if self?.removeRemoteRequested?(connection) == true { self?.refreshList() }
                            }
                        })
                    }
                    return UIMenu(children: items)
                }
            }
        default:
            return nil
        }
    }

    private func makeLocationContextMenu(url: URL, ejectable: Bool, saved: DesktopLocationPreference? = nil) -> UIContextMenuConfiguration {
        UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            var items: [UIMenuElement] = [
                UIAction(title: L10n.get("connections_open"), image: UIImage(systemName: "folder")) { [weak self] _ in
                    self?.openLocationRequested?(url)
                }
            ]
            if let openOther = self.openLocationInOtherPaneRequested {
                items.append(UIAction(title: L10n.get("location_open_other_pane"), image: UIImage(systemName: "rectangle.split.2x1")) { _ in
                    openOther(url)
                })
            }
            if ejectable {
                items.append(UIAction(title: L10n.get("eject_volume"), image: UIImage(systemName: "eject.fill")) { [weak self] _ in
                    self?.eject(url)
                })
            }
            if let saved, self.removeSMBRequested != nil {
                items.append(UIAction(title: L10n.get("location_remove"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.confirmDisconnect(title: saved.name) {
                        self?.removeSMBRequested?(saved.path)
                        self?.refreshList()
                    }
                })
            }
            return UIMenu(children: items)
        }
    }

    private func confirmDisconnect(title: String, action: @escaping () -> Void) {
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: L10n.get("media_disconnect"), message: title, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.get("media_disconnect"), style: .destructive) { _ in action() })
        present(alert, animated: true)
    }

    private func eject(_ url: URL) {
        // A paused worker may have closed all descriptors while still owning
        // resumable data on this volume. OS-level busy checks cannot see that
        // reservation, so consult the authoritative queues before unmounting.
        if let refusal = ejectRefusal?([url]) {
            operationNotice = refusal
            status.text = refusal
            return
        }
        changeVolume(L10n.get("eject_volume")) { done in
            bridge.ejectVolume(url, refusal: { [weak self] volumes in
                guard let self else { return L10n.get("transfer_paths_busy") }
                return self.ejectRefusal?(volumes)
            }) { done(nil, $0) }
        }
    }
    private func changeVolume(_ message: String, action: (@escaping (URL?, NSError?) -> Void) -> Void) {
        guard !changingVolume else { return }
        invalidateRefresh()
        changingVolume = true
        activity.startAnimating()
        status.text = message; navigationItem.leftBarButtonItem?.isEnabled = false; tableView.reloadData()
        action { [weak self] mountedURL, error in
            guard let self else { return }
            self.changingVolume = false; self.activity.stopAnimating()
            self.navigationItem.leftBarButtonItem?.isEnabled = true
            self.operationNotice = error.map { HistoryFailure($0).message } ?? L10n.get("volume_operation_complete")
            self.status.text = self.operationNotice
            self.volumesChanged?()
            if let mountedURL, error == nil, self.viewIfLoaded?.window != nil,
               self.navigationController?.isBeingDismissed != true {
                self.openLocationRequested?(mountedURL)
            } else {
                // A failed operation can leave the device list unchanged.
                // Restore row interactions even if refresh sees the same list.
                self.tableView.reloadData()
                self.refreshList()
            }
        }
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        guard !changingVolume else { return }
        switch Section.allCases[indexPath.section] {
        case .syncedFolders:
            openLocationRequested?(filteredSyncedFolders[indexPath.row].url)
        case .volumes:
            if indexPath.row == 0, showFilteredIPhone { openIPhonesRequested?() }
            else { openLocationRequested?(filteredVolumes[indexPath.row - iPhoneRowCount].url) }
        case .unmountedVolumes:
            let device = filteredUnmounted[indexPath.row]
            changeVolume(L10n.get("mount_volume")) { done in
                bridge.mountVolume(device, completion: done)
            }
        case .servers:
            switch serverRows[indexPath.row] {
            case .connectNew: connectRequested?()
            case .mounted(let place, _): openLocationRequested?(place.url)
            case .smb(_, let url):
                if let openSMB = openSMBRequested { openSMB(url) }
                else { connectRequested?() }
            case .remote(let connection):
                if let openRemote = openRemoteRequested { openRemote(connection) }
                else { remoteRepairRequested?(connection) }
            }
        case .onlineAccounts:
            switch onlineRows[indexPath.row] {
            case .oneDrive:
                switch connectionStates["onedrive"] {
                case .active, .checking, .unavailable: openOneDriveRequested?()
                default: oneDriveSignInRequested?()
                }
            case .addICloud: addCloudRequested?("iclouddrive", "iCloud Drive", false)
            case .saved(let connection):
                if let openCloud = openCloudRequested { openCloud(connection) }
                else { cloudRepairRequested?(connection) }
            }
        case .ntfs:
            bridge.showNTFSWriteSettings()
        case .applications:
            if let path = filteredApplications[indexPath.row]["path"] { applicationRequested?(URL(fileURLWithPath: path)) }
        }
    }
}
#endif
