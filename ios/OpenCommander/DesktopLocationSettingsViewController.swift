#if targetEnvironment(macCatalyst)
import UIKit

final class DesktopLocationSettingsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate {
    var cleanupRequested: (() -> Void)?
    private func trashButtons() -> [UIBarButtonItem] {
        let item = UIBarButtonItem(title: L10n.currentLanguage.hasPrefix("de") ? "Datenträger bereinigen" : "Clean up drive",
            primaryAction: UIAction { [weak self] _ in self?.closeRequested(self?.cleanupRequested) })
        item.accessibilityIdentifier = "DriveCleanup"
        return [makeAddBarButtonItem(), item] + (MCPAccess.available ? [mcpButton()] : [])
    }
    var entries: [DesktopLocationPreference]
    var changed: ([DesktopLocationPreference]) -> Void
    var chooseFolder: (@escaping (URL?) -> Void) -> Void
    var languageChanged: ((String) -> Void)?
    var darkMode = false
    var themeChanged: (() -> Void)?
    var defaultAppRequested: (() -> Void)?
    var legalRequested: (() -> Void)?
    var oneDriveRequested: (() -> Void)?
    var cloudRequested: ((CloudConnection, Bool) -> Void)?
    var cloudRepairRequested: ((CloudConnection) -> Void)?
    var cloudDisconnectRequested: ((CloudConnection) -> Bool)?
    var remoteDisconnectRequested: ((RemoteConnection) -> Bool)?
    var connectionsRequested: (() -> Void)?
    var smbRequested: ((URL) -> Void)?
    var remoteEditAllowed: ((RemoteConnection) -> Bool)?
    var remoteChanged: ((RemoteConnection) -> Void)?
    var closeRequested: ((() -> Void)?) -> Void = { _ in }
    var locationDetails: [String: String] = [:]
    var discoveredLocationPaths = Set<String>()
    var syncProviders: [String: String] = [:]
    var manageSyncProvider: ((String) -> Void)?
    var removableGoogleDriveArchives = Set<String>()
    var trashGoogleDriveArchive: ((String, @escaping (Bool) -> Void) -> Void)?
    private var pendingArchiveRemovals = Set<String>()
    private var keyboardSelection: IndexPath?
    private weak var languageDropdown: UIButton?
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let searchBar = UISearchBar()
    private var filterText = ""

    private var isFiltering: Bool { !filterText.isEmpty }
    private var displayedIndices: [Int] {
        guard isFiltering else { return Array(entries.indices) }
        let query = filterText.lowercased()
        return entries.indices.filter { idx in
            let entry = entries[idx]
            let detail = locationDetails[entry.path] ?? entry.path
            return entry.name.lowercased().contains(query) ||
                entry.path.lowercased().contains(query) ||
                detail.lowercased().contains(query)
        }
    }

    init(entries: [DesktopLocationPreference], changed: @escaping ([DesktopLocationPreference]) -> Void,
         chooseFolder: @escaping (@escaping (URL?) -> Void) -> Void) {
        self.entries = entries; self.changed = changed; self.chooseFolder = chooseFolder
        super.init(nibName: nil, bundle: nil)
        title = L10n.get("location_settings")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var canBecomeFirstResponder: Bool { true }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }
    func focusLocation(_ path: String) {
        if isFiltering {
            filterText = ""
            searchBar.text = ""
            tableView.reloadData()
        }
        guard let row = entries.firstIndex(where: { $0.path == path }) else { return }
        focusSetting(IndexPath(row: row, section: 1))
    }
    override var keyCommands: [UIKeyCommand]? {
        func key(_ input: String, _ modifiers: UIKeyModifierFlags = [], _ action: Selector) -> UIKeyCommand {
            let command = UIKeyCommand(input: input, modifierFlags: modifiers, action: action)
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
        guard presentedViewController == nil, navigationController?.presentedViewController == nil else { return [] }
        if searchBar.isFirstResponder {
            return [key(UIKeyCommand.inputEscape, [], #selector(endSearch))]
        }
        return [key(UIKeyCommand.inputEscape, [], #selector(close)),
                key("\t", [], #selector(nextSetting)), key("\t", .shift, #selector(previousSetting)),
                key(UIKeyCommand.inputDownArrow, [], #selector(nextSetting)),
                key(UIKeyCommand.inputUpArrow, [], #selector(previousSetting)),
                key("\r", [], #selector(activateSetting)), key(" ", [], #selector(toggleSetting)),
                key(UIKeyCommand.inputUpArrow, .alternate, #selector(moveSettingUp)),
                key(UIKeyCommand.inputDownArrow, .alternate, #selector(moveSettingDown)),
                key(UIKeyCommand.inputDelete, [], #selector(deleteFocusedLocation)),
                key("f", .command, #selector(focusSearch)),
                key("n", .command, #selector(addLocation))]
    }
    @objc private func focusSearch() { searchBar.becomeFirstResponder() }
    @objc private func endSearch() {
        if !filterText.isEmpty {
            filterText = ""
            searchBar.text = ""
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
    @objc private func showLanguageChoices() {
        guard presentedViewController == nil else { return }
        let picker = SettingsLanguagePickerController(code: UserDefaults.commander.string(forKey: "language") ?? "")
        picker.selected = { [weak self] in self?.selectLanguage($0) }
        picker.closed = { [weak self] in self?.becomeFirstResponder() }
        let navigation = UINavigationController(rootViewController: picker)
        navigation.preferredContentSize = picker.preferredContentSize
        navigation.modalPresentationStyle = .popover
        navigation.popoverPresentationController?.sourceView = languageDropdown ?? view
        navigation.popoverPresentationController?.sourceRect = languageDropdown?.bounds ?? .zero
        present(navigation, animated: true)
    }
    private var generalRowCount: Int { connectionsRequested != nil ? 7 : 6 }
    private var keyboardRows: [IndexPath] {
        (0..<generalRowCount).map { IndexPath(row: $0, section: 0) } + displayedIndices.indices.map { IndexPath(row: $0, section: 1) }
    }
    private func focusSetting(_ index: IndexPath) {
        guard keyboardRows.contains(index) else { return }
        keyboardSelection = index
        tableView.selectRow(at: index, animated: false, scrollPosition: .middle)
        for cell in tableView.visibleCells { decorateKeyboardFocus(cell, at: tableView.indexPath(for: cell)) }
        if index.section == 1 {
            let entry = entries[displayedIndices[index.row]]
            tableView.accessibilityValue = entry.name
        } else {
            let labels = [L10n.get("language"), L10n.get("dark"), L10n.get("folder_default_title"), L10n.get("legal_short"), "OneDrive online", L10n.get("more_apps"), L10n.get("location_manage_connections")]
            tableView.accessibilityValue = index.row < labels.count ? labels[index.row] : nil
        }
        becomeFirstResponder()
    }
    private func decorateKeyboardFocus(_ cell: UITableViewCell, at index: IndexPath?) {
        let focused = keyboardSelection != nil && index == keyboardSelection
        cell.layer.borderWidth = focused ? 2 : 0
        cell.layer.borderColor = UIColor.systemBlue.cgColor
        cell.layer.cornerRadius = focused ? 6 : 0
    }
    private func advanceSetting(_ delta: Int) {
        let rows = keyboardRows
        guard !rows.isEmpty else { return }
        let next = keyboardSelection.flatMap { rows.firstIndex(of: $0) }.map { ($0 + delta + rows.count) % rows.count }
            ?? (delta > 0 ? 0 : rows.count - 1)
        focusSetting(rows[next])
    }
    @objc private func nextSetting() { advanceSetting(1) }
    @objc private func previousSetting() { advanceSetting(-1) }
    @objc private func activateSetting() {
        guard let index = keyboardSelection, keyboardRows.contains(index) else { focusSetting(IndexPath(row: 0, section: 0)); return }
        if index.section == 0 && index.row == 0 {
            showLanguageChoices()
        } else if index.section == 0 && index.row == 1 { toggleSetting() }
        else { tableView(tableView, didSelectRowAt: index) }
    }
    @objc private func toggleSetting() {
        guard let index = keyboardSelection, keyboardRows.contains(index) else { nextSetting(); return }
        if index.section == 1 {
            let realIndex = displayedIndices[index.row]
            entries[realIndex].enabled.toggle(); entries[realIndex].visibilityConfigured = true
            save(); focusSetting(index)
        } else if index.row == 1 {
            darkMode.toggle(); themeChanged?()
            overrideUserInterfaceStyle = darkMode ? .dark : .light
            navigationController?.overrideUserInterfaceStyle = darkMode ? .dark : .light
            tableView.reloadData(); focusSetting(index)
        } else { activateSetting() }
    }
    private func moveSetting(_ delta: Int) {
        guard !isFiltering, let index = keyboardSelection, index.section == 1,
              entries.indices.contains(index.row + delta) else { return }
        let entry = entries.remove(at: index.row); entries.insert(entry, at: index.row + delta)
        save(); focusSetting(IndexPath(row: index.row + delta, section: 1))
    }
    @objc private func moveSettingUp() { moveSetting(-1) }
    @objc private func moveSettingDown() { moveSetting(1) }
    func handleForwardDelete() -> Bool {
        guard isFirstResponder, !searchBar.searchTextField.isFirstResponder,
              presentedViewController == nil, navigationController?.presentedViewController == nil else { return false }
        deleteFocusedLocation()
        return true
    }
    @objc private func deleteFocusedLocation() {
        guard let index = keyboardSelection, index.section == 1,
              displayedIndices.indices.contains(index.row) else { return }
        let entry = entries[displayedIndices[index.row]]
        if let cloud = CloudConnection.load().first(where: { $0.locationPath == entry.path }), cloudDisconnectRequested != nil {
            confirmDisconnectConnection(title: entry.name) { [weak self] in
                guard let self, self.cloudDisconnectRequested?(cloud) == true else { return }
                self.entries.removeAll { $0.path == entry.path }
                self.keyboardSelection = nil
                self.tableView.reloadData()
            }
            return
        }
        if let remote = RemoteConnection.load().first(where: { $0.locationPath == entry.path }), remoteDisconnectRequested != nil {
            confirmDisconnectConnection(title: entry.name) { [weak self] in
                guard let self, self.remoteDisconnectRequested?(remote) == true else { return }
                self.entries.removeAll { $0.path == entry.path }
                self.keyboardSelection = nil
                self.tableView.reloadData()
            }
            return
        }
        guard entry.custom else { return }
        confirmRemoveCustomLocation(entry)
    }
    private func confirmDisconnectConnection(title: String, action: @escaping () -> Void) {
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: L10n.get("media_disconnect"), message: title, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.get("media_disconnect"), style: .destructive) { _ in action() })
        present(alert, animated: true)
    }
    private func confirmRemoveCustomLocation(_ entry: DesktopLocationPreference) {
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: L10n.get("location_remove"), message: entry.name + "\n" + entry.path, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.get("location_remove"), style: .destructive) { [weak self] _ in
            self?.removeShortcut(entry.path)
        })
        present(alert, animated: true)
    }

    private func removeShortcut(_ path: String) {
        guard let index = entries.firstIndex(where: { $0.path == path && $0.custom }) else { return }
        // Connections and discovered locations are also supplied by their
        // providers. Keep their visibility preference so they stay hidden.
        if path.hasPrefix("cloud://") || path.hasPrefix("remote://") || discoveredLocationPaths.contains(path) {
            entries[index].enabled = false
            entries[index].visibilityConfigured = true
        } else {
            entries.remove(at: index)
        }
        keyboardSelection = nil
        save()
    }
    private func selectLanguage(_ code: String) {
        languageChanged?(code)
        title = L10n.get("location_settings")
        navigationItem.leftBarButtonItem?.title = L10n.get("settings_done")
        navigationItem.rightBarButtonItems = trashButtons()
        searchBar.placeholder = L10n.get("location_search_placeholder")
        tableView.reloadData()
        if let keyboardSelection { focusSetting(keyboardSelection) }
    }
    private func makeAddLocationMenu() -> UIMenu {
        let localMenu = UIMenu(title: L10n.get("location_group_local"), options: .displayInline, children: [
            UIAction(title: L10n.get("choose_folder"), image: UIImage(systemName: "folder.badge.plus")) { [weak self] _ in
                self?.addFolder()
            }
        ])
        let connectOneDrive: (() -> Void)? = oneDriveRequested.map { action in
            { [weak self] in self?.closeRequested(action) }
        }
        let cloudActions = CloudSetupPanel.addConnectionActions({ [weak self] kind, name, customClient in
            self?.startCloudSetup(kind: kind, name: name, customClient: customClient)
        }, connectOneDrive: connectOneDrive)
        let cloudMenu = UIMenu(title: L10n.get("location_group_cloud"), options: .displayInline, children: cloudActions)
        var serverActions: [UIAction] = [
            UIAction(title: "SMB", image: UIImage(systemName: "externaldrive.connected.to.line.below")) { [weak self] _ in
                self?.editSMBLocation()
            }
        ]
        for scheme in ["sftp", "ftps", "ftp"] {
            let label = scheme == "sftp" ? "SSH – SFTP" : scheme.uppercased()
            serverActions.append(UIAction(title: label, image: UIImage(systemName: "server.rack")) { [weak self] _ in
                self?.editRemote(RemoteConnection(name: "", scheme: scheme, host: "", port: scheme == "sftp" ? 22 : 21,
                    user: "", root: "/", keyPath: ""))
            })
        }
        serverActions.append(UIAction(title: L10n.get("remote_ssh_password"), image: UIImage(systemName: "key.fill")) { [weak self] _ in
            self?.editRemote(RemoteConnection(name: "", scheme: "sftp", host: "", port: 22,
                user: "", root: "/", keyPath: "", passwordAuthentication: true))
        })
        let serverMenu = UIMenu(title: L10n.get("location_group_server"), options: .displayInline, children: serverActions)
        return UIMenu(title: L10n.get("location_add"), children: [localMenu, cloudMenu, serverMenu])
    }
    private func makeAddBarButtonItem() -> UIBarButtonItem {
        let item = UIBarButtonItem(title: L10n.get("location_add"), menu: makeAddLocationMenu())
        item.accessibilityIdentifier = "LocationAddButton"
        return item
    }
    private func startCloudSetup(kind: String, name: String, customClient: Bool) {
        let base = CommanderProfile.alternate?.directory ?? HostFileSystem.homeDirectory
            .appendingPathComponent("Library/Application Support/OpenCommander")
        let config = base.appendingPathComponent("Cloud/rclone.conf").path
        let profile = CloudConnection(name: name + " online", kind: kind, remote: "", configPath: config)
        let callback = self.cloudRequested
        self.closeRequested { callback?(profile, customClient) }
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: L10n.get("settings_done"), style: .done,
            target: self, action: #selector(close))
        navigationItem.rightBarButtonItems = trashButtons()
        tableView.accessibilityIdentifier = "LocationSettingsList"
        tableView.dataSource = self
        tableView.delegate = self
        tableView.isEditing = true
        tableView.allowsSelectionDuringEditing = true

        searchBar.delegate = self
        searchBar.searchBarStyle = .minimal
        searchBar.placeholder = L10n.get("location_search_placeholder")
        searchBar.accessibilityIdentifier = "LocationSettingsSearch"
        searchBar.sizeToFit()
        tableView.tableHeaderView = searchBar

        let scrollArea = CommanderVerticalScrollArea(tableView)
        scrollArea.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollArea)
        NSLayoutConstraint.activate([
            scrollArea.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scrollArea.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scrollArea.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollArea.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])
    }
    @objc private func close() { closeRequested(nil) }
    private func save() { changed(entries); tableView.reloadData() }
    func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle { .none }
    func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool { false }
    func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool { indexPath.section == 1 && !isFiltering }
    func tableView(_ tableView: UITableView, targetIndexPathForMoveFromRowAt sourceIndexPath: IndexPath, toProposedIndexPath proposedDestinationIndexPath: IndexPath) -> IndexPath {
        proposedDestinationIndexPath.section == 1 ? proposedDestinationIndexPath : sourceIndexPath
    }
    func tableView(_ tableView: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
        guard !isFiltering, sourceIndexPath.section == 1, destinationIndexPath.section == 1 else { return }
        let entry = entries.remove(at: sourceIndexPath.row)
        entries.insert(entry, at: destinationIndexPath.row); save()
    }
    func numberOfSections(in tableView: UITableView) -> Int { 2 }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? generalRowCount : displayedIndices.count
    }
    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 1 ? L10n.get("location_settings_help") + "\n\n" + L10n.get("settings_keyboard_help") : nil
    }
    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if section == 0 { return L10n.get("settings_general") }
        let enabledCount = entries.filter(\.enabled).count
        return "\(L10n.get("location_settings")) (\(enabledCount) / \(entries.count))"
    }
    private static func providerIconImage(named name: String, enabled: Bool) -> UIImage? {
        guard let source = UIImage(named: name) else { return nil }
        let size = CGSize(width: 20, height: 20)
        return UIGraphicsImageRenderer(size: size).image { _ in
            source.draw(in: CGRect(origin: .zero, size: size), blendMode: .normal, alpha: enabled ? 1.0 : 0.45)
        }.withRenderingMode(.alwaysOriginal)
    }

    private func locationImage(for entry: DesktopLocationPreference) -> (UIImage?, UIColor) {
        if entry.path == DesktopLocationPreferences.oneDriveOnlinePath,
           let img = Self.providerIconImage(named: "ProviderOneDrive", enabled: entry.enabled) {
            return (img, .systemBlue)
        }
        if let cloud = CloudConnection.load().first(where: { $0.locationPath == entry.path }),
           let icon = cloud.providerIconName,
           let img = Self.providerIconImage(named: icon, enabled: entry.enabled) {
            return (img, .systemBlue)
        }
        if let remote = RemoteConnection.load().first(where: { $0.locationPath == entry.path }),
           let img = Self.providerIconImage(named: remote.scheme == "sftp" ? "ProviderSFTP" : "ProviderFTP", enabled: entry.enabled) {
            return (img, .systemIndigo)
        }
        let (symbol, tint) = iconForLocation(entry)
        return (UIImage(systemName: symbol), entry.enabled ? tint : .tertiaryLabel)
    }

    private func iconForLocation(_ entry: DesktopLocationPreference) -> (String, UIColor) {
        if entry.path == DesktopLocationPreferences.connectedIPhonesPath { return ("iphone", .systemBlue) }
        if entry.path == DesktopLocationPreferences.oneDriveOnlinePath || entry.path.hasPrefix("cloud://") { return ("cloud.fill", .systemBlue) }
        if entry.path.hasPrefix("smb://") || entry.path.hasPrefix("remote://") { return ("server.rack", .systemIndigo) }
        if entry.path == "/" { return ("desktopcomputer", .secondaryLabel) }
        if entry.path == HostFileSystem.homeDirectory.path { return ("house.fill", .systemBlue) }
        if entry.path == HostFileSystem.downloadsDirectory.path { return ("arrow.down.circle.fill", .systemBlue) }
        if entry.path == HostFileSystem.desktopDirectory.path { return ("menubar.dock.rectangle", .systemTeal) }
        if entry.path.hasPrefix("/Volumes/") { return ("externaldrive.fill", .systemOrange) }
        return ("folder.fill", .systemBlue)
    }
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            let cell = UITableViewCell(style: indexPath.row == 4 ? .subtitle : .default, reuseIdentifier: nil)
            decorateKeyboardFocus(cell, at: indexPath)
            if indexPath.row == 1 {
                cell.textLabel?.text = L10n.get("dark")
                cell.imageView?.image = UIImage(systemName: darkMode ? "moon.fill" : "sun.max.fill")
                cell.imageView?.tintColor = darkMode ? .systemIndigo : .systemOrange
                let toggle = UISwitch()
                toggle.isOn = darkMode
                toggle.accessibilityIdentifier = "SettingsThemeSwitch"
                toggle.addAction(UIAction { [weak self] _ in
                    guard let self else { return }
                    self.darkMode.toggle()
                    self.themeChanged?()
                    self.overrideUserInterfaceStyle = self.darkMode ? .dark : .light
                    self.navigationController?.overrideUserInterfaceStyle = self.darkMode ? .dark : .light
                    self.tableView.reloadRows(at: [IndexPath(row: 1, section: 0)], with: .none)
                }, for: .valueChanged)
                cell.accessoryView = toggle
                cell.editingAccessoryView = toggle
                cell.selectionStyle = .none
                return cell
            }
            if indexPath.row > 1 {
                if indexPath.row == 6 {
                    cell.textLabel?.text = L10n.get("location_manage_connections")
                    cell.imageView?.image = UIImage(systemName: "externaldrive.connected.to.line.below")
                    cell.imageView?.tintColor = .systemBlue
                    cell.accessibilityIdentifier = "SettingsManageConnections"
                    cell.accessoryType = .disclosureIndicator
                    cell.editingAccessoryType = .disclosureIndicator
                    return cell
                }
                if indexPath.row == 5 {
                    cell.textLabel?.text = L10n.get("more_apps")
                    cell.imageView?.image = UIImage(systemName: "square.grid.2x2")
                    cell.accessibilityIdentifier = "SettingsMoreApps"
                    cell.accessoryType = .disclosureIndicator
                    cell.editingAccessoryType = .disclosureIndicator
                    return cell
                }
                if indexPath.row == 4 {
                    cell.textLabel?.text = "OneDrive online"
                    cell.detailTextLabel?.text = L10n.get("cloud_sign_in_again")
                    cell.detailTextLabel?.numberOfLines = 0
                    cell.imageView?.image = UIImage(systemName: "cloud.fill")
                    cell.imageView?.tintColor = .systemBlue
                    cell.accessibilityIdentifier = "SettingsOneDriveSignIn"
                } else {
                    cell.textLabel?.text = L10n.get(indexPath.row == 2 ? "folder_default_title" : "legal_short")
                    cell.imageView?.image = UIImage(systemName: indexPath.row == 2 ? "folder.badge.gearshape" : "doc.text")
                }
                cell.accessoryType = .disclosureIndicator
                cell.editingAccessoryType = .disclosureIndicator
                return cell
            }
            cell.textLabel?.text = L10n.get("language")
            cell.imageView?.image = UIImage(systemName: "globe")
            cell.selectionStyle = .none
            let dropdown = UIButton(type: .system)
            languageDropdown = dropdown
            let selected = UserDefaults.commander.string(forKey: "language") ?? ""
            let choices = ViewController.languageChoices
            let selectedLanguage = choices.first { $0.1 == selected }?.0 ?? L10n.get("language_system")
            dropdown.setTitle(selectedLanguage + " ▾", for: .normal)
            dropdown.accessibilityIdentifier = "SettingsLanguageDropdown"
            dropdown.accessibilityLabel = L10n.get("language")
            dropdown.accessibilityValue = selectedLanguage
            dropdown.addTarget(self, action: #selector(showLanguageChoices), for: .touchUpInside)
            dropdown.sizeToFit()
            cell.accessoryView = dropdown
            cell.editingAccessoryView = dropdown
            return cell
        }
        let entry = entries[displayedIndices[indexPath.row]]
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        decorateKeyboardFocus(cell, at: indexPath)
        cell.showsReorderControl = !isFiltering
        let (img, tint) = locationImage(for: entry)
        cell.imageView?.image = img
        cell.imageView?.tintColor = tint
        cell.textLabel?.text = entry.name
        cell.textLabel?.textColor = entry.enabled ? .label : .secondaryLabel
        cell.detailTextLabel?.text = locationDetails[entry.path] ?? entry.path
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.detailTextLabel?.numberOfLines = 2
        cell.accessibilityIdentifier = "LocationSetting-\(entry.path)"
        let toggle = UISwitch()
        toggle.isOn = entry.enabled
        toggle.accessibilityLabel = entry.name
        toggle.accessibilityIdentifier = "LocationVisible-\(entry.path)"
        toggle.addAction(UIAction { [weak self, weak toggle] _ in
            self?.setLocationVisibility(toggle?.isOn == true, for: entry.path)
        }, for: .valueChanged)
        let accountAction: UIAction?
        let macRemoval = macRemovalAction(for: entry)
        if let macRemoval {
            accountAction = macRemoval
        } else if entry.path == DesktopLocationPreferences.oneDriveOnlinePath, let action = oneDriveRequested {
            accountAction = UIAction(title: L10n.get("onedrive_open_online")) { [weak self] _ in
                self?.closeRequested(action)
            }
        } else if let profile = CloudConnection.load().first(where: { $0.locationPath == entry.path }),
                  let action = cloudRepairRequested {
            accountAction = UIAction(title: L10n.get("cloud_repair_connection")) { [weak self] _ in
                self?.closeRequested { action(profile) }
            }
        } else if let profile = RemoteConnection.load().first(where: { $0.locationPath == entry.path }) {
            accountAction = UIAction(title: L10n.get("cloud_repair_connection")) { [weak self] _ in
                self?.editRemote(profile)
            }
        } else if entry.path.hasPrefix("smb://"), let url = RemoteConnection.savedSMBLocationURL(entry.path),
                  let action = smbRequested {
            accountAction = UIAction(title: L10n.get("connect")) { [weak self] _ in
                self?.closeRequested { action(url) }
            }
        } else {
            accountAction = nil
        }
        let accessory: UIView
        if let accountAction {
            let repair = UIButton(type: .system, primaryAction: accountAction)
            let identifier = removableGoogleDriveArchives.contains(entry.path) ? "LocationTrashArchive-" :
                macRemoval != nil ? "LocationRemoveFromMac-" : "LocationRepair-"
            repair.accessibilityIdentifier = identifier + entry.path
            repair.isEnabled = !pendingArchiveRemovals.contains(entry.path)
            repair.accessibilityLabel = "\(accountAction.title) \(entry.name)"
            let controls = UIStackView(arrangedSubviews: [repair, toggle])
            controls.spacing = 8
            controls.alignment = .center
            controls.frame.size = controls.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
            accessory = controls
        } else {
            accessory = toggle
        }
        cell.accessoryView = accessory
        cell.editingAccessoryView = accessory
        return cell
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPath.section == 1, displayedIndices.indices.contains(indexPath.row) else { return nil }
        let realIndex = displayedIndices[indexPath.row]
        let entry = entries[realIndex]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            var items: [UIMenuElement] = [
                UIAction(title: L10n.get("location_edit"), image: UIImage(systemName: "pencil")) { [weak self] _ in
                    self?.tableView(tableView, didSelectRowAt: indexPath)
                }
            ]
            if let action = self.macRemovalAction(for: entry) {
                items.append(action)
            }
            items.append(UIAction(title: L10n.get(entry.enabled ? "location_hide_from_bar" : "location_show_in_bar"),
                                  image: UIImage(systemName: entry.enabled ? "eye.slash" : "eye")) { [weak self] _ in
                self?.setLocationVisibility(!entry.enabled, for: entry.path)
            })
            if !self.isFiltering {
                if realIndex > 0 {
                    items.append(UIAction(title: L10n.get("location_move_left"), image: UIImage(systemName: "arrow.up")) { [weak self] _ in
                        guard let self, self.entries.indices.contains(realIndex) else { return }
                        let moved = self.entries.remove(at: realIndex)
                        self.entries.insert(moved, at: realIndex - 1)
                        self.save()
                    })
                }
                if realIndex + 1 < self.entries.count {
                    items.append(UIAction(title: L10n.get("location_move_right"), image: UIImage(systemName: "arrow.down")) { [weak self] _ in
                        guard let self, self.entries.indices.contains(realIndex) else { return }
                        let moved = self.entries.remove(at: realIndex)
                        self.entries.insert(moved, at: realIndex + 1)
                        self.save()
                    })
                }
            }
            if let cloud = CloudConnection.load().first(where: { $0.locationPath == entry.path }), self.cloudDisconnectRequested != nil {
                items.append(UIAction(title: L10n.get("media_disconnect"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.confirmDisconnectConnection(title: entry.name) { [weak self] in
                        guard let self, self.cloudDisconnectRequested?(cloud) == true else { return }
                        self.entries.removeAll { $0.path == entry.path }
                        self.keyboardSelection = nil
                        self.tableView.reloadData()
                    }
                })
            } else if let remote = RemoteConnection.load().first(where: { $0.locationPath == entry.path }), self.remoteDisconnectRequested != nil {
                items.append(UIAction(title: L10n.get("media_disconnect"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.confirmDisconnectConnection(title: entry.name) { [weak self] in
                        guard let self, self.remoteDisconnectRequested?(remote) == true else { return }
                        self.entries.removeAll { $0.path == entry.path }
                        self.keyboardSelection = nil
                        self.tableView.reloadData()
                    }
                })
            } else if entry.custom {
                items.append(UIAction(title: L10n.get("location_remove"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.confirmRemoveCustomLocation(entry)
                })
            }
            return UIMenu(children: items)
        }
    }

    private func setLocationVisibility(_ visible: Bool, for path: String) {
        guard let index = entries.firstIndex(where: { $0.path == path }) else { return }
        entries[index].enabled = visible
        entries[index].visibilityConfigured = true
        save()
    }

    private func macRemovalAction(for entry: DesktopLocationPreference) -> UIAction? {
        let isArchive = removableGoogleDriveArchives.contains(entry.path)
        guard isArchive || syncProviders[entry.path] != nil else { return nil }
        return UIAction(title: L10n.get("location_remove_from_mac"),
                        attributes: pendingArchiveRemovals.contains(entry.path) ? .disabled : []) { [weak self] _ in
            if isArchive { self?.confirmArchiveRemoval(entry) }
            else { self?.showSyncRemovalOptions(entry) }
        }
    }

    private func showSyncRemovalOptions(_ entry: DesktopLocationPreference) {
        guard let provider = syncProviders[entry.path], presentedViewController == nil else { return }
        let key = ["Google Drive": "location_remove_sync_google", "iCloud Drive": "location_remove_sync_icloud",
                   "OneDrive": "location_remove_sync_onedrive"][provider] ?? "location_remove_sync_help"
        let alert = UIAlertController(title: L10n.get("location_remove_from_mac"),
            message: entry.name + "\n\n" + L10n.get(key), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        if let manageSyncProvider {
            let title = provider == "iCloud Drive" ? L10n.get("open_system_settings") : L10n.get("location_open_sync_provider", provider)
            alert.addAction(UIAlertAction(title: title, style: .default) { _ in manageSyncProvider(provider) })
        }
        if entry.enabled {
            alert.addAction(UIAlertAction(title: L10n.get("location_hide_from_bar"), style: .default) { [weak self] _ in
                self?.setLocationVisibility(false, for: entry.path)
            })
        }
        present(alert, animated: true)
    }

    private func confirmArchiveRemoval(_ entry: DesktopLocationPreference) {
        guard let trashGoogleDriveArchive, !pendingArchiveRemovals.contains(entry.path),
              presentedViewController == nil else { return }
        let alert = UIAlertController(title: L10n.get("location_archive_trash"),
            message: L10n.get("location_archive_trash_confirm", entry.path), preferredStyle: .alert)
        let cancel = UIAlertAction(title: L10n.get("cancel"), style: .cancel)
        alert.addAction(cancel)
        alert.addAction(UIAlertAction(title: L10n.get("move_to_trash"), style: .destructive) { [weak self] _ in
            guard let self, self.pendingArchiveRemovals.insert(entry.path).inserted else { return }
            self.tableView.reloadData()
            trashGoogleDriveArchive(entry.path) { [weak self] success in
                guard let self else { return }
                self.pendingArchiveRemovals.remove(entry.path)
                if !success { self.tableView.reloadData() }
            }
        })
        alert.preferredAction = cancel
        present(alert, animated: true)
    }

    func archiveWasRemoved(_ path: String) {
        entries.removeAll { $0.path == path }
        removableGoogleDriveArchives.remove(path)
        locationDetails.removeValue(forKey: path)
        keyboardSelection = nil
        tableView.reloadData()
    }
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        focusSetting(indexPath)
        if indexPath.section == 0 {
            if indexPath.row == 5 {
                DesktopBridge.shared?.openFile(CommanderHandbook.moreAppsURL, application: nil) { _, _ in }
                return
            }
            let action = indexPath.row == 2 ? defaultAppRequested : indexPath.row == 3 ? legalRequested : indexPath.row == 4 ? oneDriveRequested : indexPath.row == 6 ? connectionsRequested : nil
            if let action { closeRequested(action) }
            return
        }
        let entry = entries[displayedIndices[indexPath.row]]
        if entry.path.hasPrefix("smb://") {
            editSMBLocation(entry)
            return
        }
        if let cloud = CloudConnection.load().first(where: { $0.locationPath == entry.path }), let callback = cloudRequested {
            closeRequested { callback(cloud, false) }; return
        }
        if let remote = RemoteConnection.load().first(where: { $0.locationPath == entry.path }) {
            editRemote(remote); return
        }
        let message = entry.path == DesktopLocationPreferences.connectedIPhonesPath
            ? L10n.get("iphone_location_help") : entry.path
        let alert = UIAlertController(title: L10n.get("location_rename"), message: message, preferredStyle: .alert)
        alert.addTextField { $0.text = entry.name }
        alert.addAction(UIAlertAction(title: L10n.get("settings_save"), style: .default) { [weak self] _ in
            guard let self, let name = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty, let index = self.entries.firstIndex(where: { $0.path == entry.path }) else { return }
            self.entries[index].name = name
            self.save()
            if let row = self.displayedIndices.firstIndex(of: index) {
                self.focusSetting(IndexPath(row: row, section: 1))
            }
        })
        alert.preferredAction = alert.actions.first
        if entry.custom {
            alert.addAction(UIAlertAction(title: L10n.get("location_remove"), style: .destructive) { [weak self] _ in
                self?.removeShortcut(entry.path)
            })
        }
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        present(alert, animated: true)
    }
    @objc private func addLocation() {
        let menu = UIAlertController(title: L10n.get("location_add"), message: nil, preferredStyle: .actionSheet)
        menu.addAction(UIAlertAction(title: L10n.get("choose_folder"), style: .default) { [weak self] _ in self?.addFolder() })
        menu.addAction(UIAlertAction(title: "SMB", style: .default) { [weak self] _ in
            self?.dismiss(animated: true) { [weak self] in self?.editSMBLocation() }
        })
        for entry in CloudSetupPanel.addConnectionChoices {
            menu.addAction(UIAlertAction(title: entry.title, style: .default) { [weak self] _ in
                self?.startCloudSetup(kind: entry.kind, name: entry.name, customClient: entry.customClient)
            })
        }
        for scheme in ["ftps", "sftp", "ftp"] {
            menu.addAction(UIAlertAction(title: scheme == "sftp" ? "SSH – SFTP" : scheme.uppercased(), style: .default) { [weak self] _ in
                self?.editRemote(RemoteConnection(name: "", scheme: scheme, host: "", port: scheme == "sftp" ? 22 : 21,
                    user: "", root: "/", keyPath: ""))
            })
        }
        menu.addAction(UIAlertAction(title: L10n.get("remote_ssh_password"), style: .default) { [weak self] _ in
            self?.editRemote(RemoteConnection(name: "", scheme: "sftp", host: "", port: 22,
                user: "", root: "/", keyPath: "", passwordAuthentication: true))
        })
        menu.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        menu.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
        present(menu, animated: true)
    }
    private func editSMBLocation(_ entry: DesktopLocationPreference? = nil) {
        let alert = UIAlertController(title: "SMB", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = entry?.name
            field.placeholder = L10n.get("remote_name")
            field.accessibilityIdentifier = "SMBLocationName"
        }
        alert.addTextField { field in
            field.text = entry?.path
            field.placeholder = "nas.local/Public"
            field.accessibilityLabel = L10n.get("remote_host")
            field.accessibilityIdentifier = "SMBLocationAddress"
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            field.keyboardType = .URL
        }
        func alreadySaved(_ url: URL, entries: [DesktopLocationPreference]) -> Bool {
            entries.contains { existing in
                existing.path != entry?.path && existing.path.hasPrefix("smb://") &&
                    RemoteConnection.savedSMBLocationURL(existing.path) == url
            }
        }
        let save = UIAlertAction(title: L10n.get("settings_save"), style: .default) { [weak self, weak alert] _ in
            guard let self, let fields = alert?.textFields,
                  let url = RemoteConnection.savedSMBLocationURL(fields[1].text ?? ""),
                  !alreadySaved(url, entries: self.entries) else { return }
            let name = fields[0].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let defaultName = url.lastPathComponent.isEmpty ? (url.host ?? "SMB") : url.lastPathComponent
            let location = DesktopLocationPreference(path: url.absoluteString, name: name.isEmpty ? defaultName : name,
                enabled: entry?.enabled ?? true, custom: true, visibilityConfigured: entry?.visibilityConfigured)
            if let entry {
                guard let index = self.entries.firstIndex(where: { $0.path == entry.path }) else { return }
                self.entries[index] = location
            } else {
                self.entries.append(location)
            }
            self.save()
        }
        alert.addAction(save)
        alert.preferredAction = save
        if let address = alert.textFields?.last {
            let refresh = { [weak self, weak alert, weak address, weak save] in
                guard let self, let alert, let address, let save else { return }
                let text = address.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if let url = RemoteConnection.savedSMBLocationURL(text) {
                    save.isEnabled = !alreadySaved(url, entries: self.entries)
                    alert.message = save.isEnabled ? nil : L10n.get("target_exists_title")
                } else {
                    save.isEnabled = false
                    alert.message = text.isEmpty ? nil : L10n.get("invalid_server_address")
                }
            }
            address.addAction(UIAction { _ in refresh() }, for: .editingChanged)
            refresh()
        }
        if let entry {
            alert.addAction(UIAlertAction(title: L10n.get("location_remove"), style: .destructive) { [weak self] _ in
                self?.entries.removeAll { $0.path == entry.path }
                self?.save()
            })
        }
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        present(alert, animated: true)
    }
    func editRemote(_ connection: RemoteConnection) {
        let isExisting = entries.contains(where: { $0.path == connection.locationPath })
        let editor = RemoteConnectionEditorController(connection: connection, isExisting: isExisting)
        editor.onSave = { [weak self] updated, password, remember in
            guard let self else { return }
            try self.saveRemote(updated, password: password, remember: remember)
        }
        editor.onRemove = { [weak self] in
            guard let self else { return }
            guard self.remoteEditAllowed?(connection) != false else { throw CloudConnection.failure("transfer_paths_busy") }
            try RemotePasswordStore.shared.remove(connection)
            try RemoteConnection.save(RemoteConnection.load().filter { $0.id != connection.id })
            self.entries.removeAll { $0.path == connection.locationPath }
            self.save()
            self.remoteChanged?(connection)
        }
        let navigation = UINavigationController(rootViewController: editor)
        navigation.modalPresentationStyle = .formSheet
        navigation.preferredContentSize = CGSize(width: 520, height: 540)
        navigation.overrideUserInterfaceStyle = darkMode ? .dark : .light
        present(navigation, animated: true)
    }
    private func saveRemote(_ remote: RemoteConnection, password: String?, remember: Bool?) throws {
        var remote = remote
        try remote.validate()
        guard remoteEditAllowed?(remote) != false else { throw CloudConnection.failure("transfer_paths_busy") }
        var profiles = RemoteConnection.load()
        let previous = profiles.firstIndex { $0.id == remote.id }
        let previousConnection = previous.map { profiles[$0] }
        try RemotePasswordStore.shared.update(&remote, previous: previousConnection, password: password, remember: remember)
        if let previous { profiles[previous] = remote }
        else { profiles.append(remote) }
        try RemoteConnection.save(profiles)
        if let index = entries.firstIndex(where: { $0.path == remote.locationPath }) {
            if remote.name != previousConnection?.name { entries[index].name = remote.name }
        } else {
            entries.append(DesktopLocationPreference(path: remote.locationPath, name: remote.name, enabled: true, custom: true))
        }
        locationDetails[remote.locationPath] = remote.displayAddress; save()
        if previousConnection != nil && previousConnection != remote { remoteChanged?(remote) }
    }
    private func addFolder() {
        chooseFolder { [weak self] url in
            guard let self, let url else { return }
            let scope = url.startAccessingSecurityScopedResource()
            defer { if scope { url.stopAccessingSecurityScopedResource() } }
            let canonical = url.resolvingSymlinksInPath().standardizedFileURL
            if !self.entries.contains(where: { $0.path == canonical.path }) {
                self.entries.append(DesktopLocationPreference(path: canonical.path, name: canonical.lastPathComponent,
                    enabled: true, custom: true,
                    bookmark: try? url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)))
                self.save()
            }
        }
    }
}

#if targetEnvironment(macCatalyst)
/// New connections share one form. Existing profiles keep the advanced editor.
@MainActor final class ServerConnectionSetupController: UIViewController {
    private let protocols = ["smb", "sftp", "ftp", "ftps", "nfs", "afp", "webdav"]
    private let protocolPicker = UISegmentedControl(items: ["SMB", "SFTP", "FTP", "FTPS", "NFS", "AFP", "WebDAV"])
    private let authentication = UISegmentedControl(items: [L10n.get("server_setup_password"), L10n.get("server_setup_ssh_key")])
    private let address = UITextField(), name = UITextField(), user = UITextField(), password = UITextField()
    private let port = UITextField(), folder = UITextField(), key = UITextField()
    private let certificate = UITextField()
    private let hint = UILabel(), status = UILabel()
    private let remember = UISwitch()
    private let form = UIStackView()
    private let scroll = UIScrollView()
    private var remoteOptions: UIStackView!
    private var passwordRow: UIStackView!
    private var rememberRow: UIStackView!
    private var keyRow: UIStackView!
    private var certificateRow: UIStackView!
    private var userRow: UIStackView!
    private var nameRow: UIStackView!
    private var checking = false
    private var connectionTask: Task<Void, Never>?
    private var scheme: String { protocols[protocolPicker.selectedSegmentIndex] }
    private var usesKey: Bool { scheme == "sftp" && authentication.selectedSegmentIndex == 1 }
    private var usesSystemOpen: Bool { ["nfs", "afp"].contains(scheme) }
    private var usesWebDAV: Bool { scheme == "webdav" }

    var onSMB: ((URL, String?, String?, String?, @escaping (Result<URL, Error>) -> Void) -> Void)?
    var onSystemOpen: ((URL) -> Void)?
    var onMountedShareOpened: ((URL) -> Void)?
    var onWebDAV: ((URL, String?, String?, @escaping (URL?, NSError?) -> Void) -> Void)?
    var onRemoteVerified: ((RemoteConnection, String?, Bool) throws -> RemoteConnection)?
    var onRemoteOpened: ((RemoteConnection) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L10n.get("connect_to_server")
        view.backgroundColor = .systemGroupedBackground
        view.accessibilityIdentifier = "ServerConnectionSetup"
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: L10n.get("cancel"), style: .plain, target: self, action: #selector(close))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: L10n.get("connect"), style: .done, target: self, action: #selector(connect))
        navigationItem.rightBarButtonItem?.accessibilityIdentifier = "ServerSetupConnect"

        protocolPicker.selectedSegmentIndex = 0
        protocolPicker.accessibilityLabel = L10n.get("server_setup_protocol")
        protocolPicker.accessibilityIdentifier = "ServerSetupProtocol"
        protocolPicker.addTarget(self, action: #selector(protocolChanged), for: .valueChanged)
        authentication.selectedSegmentIndex = 0
        authentication.accessibilityIdentifier = "ServerSetupAuthentication"
        authentication.addTarget(self, action: #selector(authenticationChanged), for: .valueChanged)
        password.isSecureTextEntry = true
        password.textContentType = .password
        user.textContentType = .username
        address.keyboardType = .URL
        address.placeholder = "nas.local / 192.168.0.22"
        port.keyboardType = .numberPad
        folder.placeholder = "/"
        for label in [hint, status] {
            label.numberOfLines = 0
            label.font = .preferredFont(forTextStyle: .footnote)
            label.textColor = .secondaryLabel
        }
        status.accessibilityIdentifier = "ServerSetupStatus"

        remoteOptions = stack([row("remote_port", control: port, id: "Port"),
                               row("remote_root", control: folder, id: "Folder")])
        passwordRow = row("server_setup_password", control: password, id: "Password")
        rememberRow = row("server_setup_saved", control: remember, id: "Remember")
        userRow = row("remote_user", control: user, id: "User")
        nameRow = row("remote_name", control: name, id: "Name")
        certificateRow = row("remote_tls_ca", control: certificate, id: "Certificate")
        let choose = UIButton(type: .system)
        choose.setTitle(L10n.get("remote_choose_key"), for: .normal)
        choose.addAction(UIAction { [weak self] _ in
            DesktopBridge.shared?.chooseCloudConfiguration(title: L10n.get("remote_choose_key")) { [weak self] url in
                if let url { self?.key.text = url.path }
            }
        }, for: .touchUpInside)
        keyRow = stack([row("remote_key", control: key, id: "Key"), choose])

        form.axis = .vertical
        form.spacing = 12
        let fields = [protocolPicker, row("server_setup_address", control: address, id: "Address"), hint, status,
                      nameRow!, remoteOptions!, userRow!, authentication, passwordRow!, rememberRow!, keyRow!, certificateRow!]
        fields.forEach { form.addArrangedSubview($0) }
        scroll.translatesAutoresizingMaskIntoConstraints = false
        form.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(form)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: safe.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            form.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
            form.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
            form.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 18),
            form.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -18),
            form.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48)
        ])
        updateFields()
    }

    private func stack(_ views: [UIView]) -> UIStackView {
        let result = UIStackView(arrangedSubviews: views)
        result.axis = .vertical
        result.spacing = 8
        return result
    }

    private func row(_ key: String, control: UIView, id: String) -> UIStackView {
        let caption = UILabel()
        caption.text = L10n.get(key)
        caption.font = .preferredFont(forTextStyle: .subheadline)
        caption.numberOfLines = 0
        caption.isAccessibilityElement = false
        control.accessibilityIdentifier = "ServerSetup" + id
        control.accessibilityLabel = caption.text
        if let field = control as? UITextField {
            field.borderStyle = .roundedRect
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            field.addTarget(self, action: #selector(connect), for: .editingDidEndOnExit)
            return stack([caption, field])
        }
        let result = UIStackView(arrangedSubviews: [caption, control])
        result.spacing = 12
        return result
    }

    @objc private func protocolChanged() {
        password.text = nil
        port.text = nil
        updateFields()
    }

    @objc private func authenticationChanged() {
        password.text = nil
        updateFields()
    }

    private func updateFields() {
        let smb = scheme == "smb"
        let systemCredentials = usesSystemOpen || usesWebDAV
        remoteOptions.isHidden = smb || systemCredentials
        nameRow.isHidden = systemCredentials
        userRow.isHidden = usesSystemOpen
        authentication.isHidden = scheme != "sftp"
        passwordRow.isHidden = usesKey || usesSystemOpen
        rememberRow.isHidden = smb || usesKey || systemCredentials
        keyRow.isHidden = !usesKey
        certificateRow.isHidden = scheme != "ftps"
        port.placeholder = scheme == "sftp" ? "22" : "21"
        address.placeholder = usesWebDAV ? "https://ewebdav.pcloud.com" : "nas.local / 192.168.0.22"
        let hintKey: String
        switch scheme {
        case "smb": hintKey = "server_setup_smb_hint"
        case "ftp": hintKey = "server_setup_ftp_hint"
        case "nfs", "afp": hintKey = "server_setup_system_hint"
        case "webdav": hintKey = "server_setup_webdav_hint"
        default: hintKey = "server_setup_remote_hint"
        }
        hint.text = L10n.get(hintKey)
        showStatus(nil)
    }

    private func value(_ field: UITextField) -> String {
        field.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
    private func optional(_ value: String) -> String? { value.isEmpty ? nil : value }

    private func showStatus(_ message: String?, error: Bool = false) {
        status.text = message
        status.textColor = error ? .systemRed : .secondaryLabel
        status.isHidden = message == nil
        if error, let message {
            view.layoutIfNeeded()
            scroll.scrollRectToVisible(status.convert(status.bounds, to: scroll), animated: true)
            UIAccessibility.post(notification: .announcement, argument: message)
        }
    }

    private func setChecking(_ value: Bool) {
        checking = value
        isModalInPresentation = value
        form.isUserInteractionEnabled = !value
        navigationItem.rightBarButtonItem?.isEnabled = !value
        navigationItem.leftBarButtonItem?.isEnabled = !value
        showStatus(value ? L10n.get("server_setup_connecting") : nil)
    }

    @objc private func close() {
        connectionTask?.cancel()
        dismiss(animated: true)
    }

    @objc private func connect() {
        guard !checking else { return }
        if usesWebDAV {
            guard let url = RemoteConnection.webDAVAddress(value(address)), let onWebDAV else {
                showStatus(L10n.get("remote_webdav_invalid"), error: true)
                return
            }
            let username = optional(value(user))
            let secret = optional(password.text ?? "")
            guard RemoteConnection.validWebDAVCredentials(user: username, password: secret) else {
                showStatus(L10n.get("remote_webdav_credentials"), error: true)
                return
            }
            view.endEditing(true)
            password.text = nil
            setChecking(true)
            onWebDAV(url, username, secret) { [weak self] location, error in
                guard let self else { return }
                self.setChecking(false)
                if let location {
                    let open = self.onMountedShareOpened
                    self.dismiss(animated: true) { open?(location) }
                } else if let error {
                    self.showStatus(HistoryFailure.presentation(error), error: true)
                } else {
                    self.showStatus(L10n.get("server_connection_failed"), error: true)
                }
            }
            return
        }
        guard let url = RemoteConnection.serverAddress(value(address), scheme: scheme), let host = url.host else {
            showStatus(L10n.get("invalid_server_address"), error: true)
            return
        }
        view.endEditing(true)
        if usesSystemOpen {
            let open = onSystemOpen
            dismiss(animated: true) { open?(url) }
            return
        }
        let entered = optional(password.text ?? "")
        if scheme == "smb" {
            guard let onSMB, let share = RemoteConnection.savedSMBLocationURL(url.absoluteString) else {
                showStatus(L10n.get("invalid_server_address"), error: true)
                return
            }
            setChecking(true)
            onSMB(share, optional(value(user)), entered, optional(value(name))) { [weak self] result in
                guard let self else { return }
                self.setChecking(false)
                switch result {
                case .success(let location):
                    let open = self.onMountedShareOpened
                    self.dismiss(animated: true) { open?(location) }
                case .failure(let error):
                    let message = error is CancellationError ? L10n.get("history_error_cancelled") : HistoryFailure.presentation(error)
                    self.showStatus(message, error: true)
                }
            }
            return
        }
        let portText = value(port)
        let selectedPort = portText.isEmpty ? (url.port ?? (scheme == "sftp" ? 22 : 21)) : (Int(portText) ?? 0)
        var root = optional(value(folder)) ?? optional(url.path) ?? "/"
        while root.count > 1 && root.hasSuffix("/") { root.removeLast() }
        let profile = RemoteConnection(name: optional(value(name)) ?? host, scheme: scheme,
            host: host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")), port: selectedPort,
            user: value(user), root: root, keyPath: usesKey ? (value(key) as NSString).expandingTildeInPath : "",
            passwordAuthentication: scheme == "sftp" ? !usesKey : nil,
            tlsCAPath: scheme == "ftps" ? optional((value(certificate) as NSString).expandingTildeInPath) : nil)
        do { try profile.validate() } catch {
            showStatus(HistoryFailure.presentation(error), error: true)
            return
        }
        if scheme == "sftp" { confirmHost(profile, password: usesKey ? nil : entered) }
        else { verifyAndSave(profile, password: entered) }
    }

    private func confirmHost(_ profile: RemoteConnection, password: String?) {
        guard let bridge = DesktopBridge.shared, let encoded = try? JSONEncoder().encode(profile) else { return }
        setChecking(true)
        bridge.remoteHostKeys(encoded) { [weak self] keys, error in
            guard let self else { return }
            self.setChecking(false)
            guard error == nil, let keys, let fingerprints = try? RemoteConnection.fingerprints(keys) else {
                self.showStatus(error.map { HistoryFailure.presentation($0) } ?? L10n.get("remote_ssh_failed"), error: true)
                return
            }
            let prompt = UIAlertController(title: L10n.get("remote_check_host"),
                message: profile.host + ":\(profile.port)\n\n" + fingerprints + "\n\n" + L10n.get("remote_trust_help"), preferredStyle: .alert)
            prompt.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
            prompt.addAction(UIAlertAction(title: L10n.get("connect"), style: .default) { [weak self] _ in
                var trusted = profile
                trusted.trustedHostKeys = keys
                self?.verifyAndSave(trusted, password: password)
            })
            self.present(prompt, animated: true)
        }
    }

    private func verifyAndSave(_ profile: RemoteConnection, password: String?) {
        let persistPassword = profile.usesPassword && remember.isOn
        if persistPassword, password == nil {
            showStatus(L10n.get("remote_password_enter"), error: true)
            return
        }
        setChecking(true)
        connectionTask = Task { @MainActor [weak self] in
            do {
                try await DirectoryReadDeadline.read(within: 20) {
                    _ = try await RemoteFileClient(profile, password: { password }).children(of: nil)
                }
                guard !Task.isCancelled, let self, let save = self.onRemoteVerified else { return }
                let saved = try save(profile, password, persistPassword)
                self.setChecking(false)
                let open = self.onRemoteOpened
                self.dismiss(animated: true) { open?(saved) }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.setChecking(false)
                let message = error is DirectoryReadDeadline ? L10n.get("server_connection_timeout") : HistoryFailure.presentation(error)
                self.showStatus(message, error: true)
            }
        }
    }
}
#endif

/// Dedicated labelled form sheet for SFTP / FTP / FTPS server configuration,
/// replacing the multi-field system alert for readability and keyboard ergonomics.
@MainActor final class RemoteConnectionEditorController: UITableViewController {
    private let original: RemoteConnection
    private let isExisting: Bool
    private let keyAuthentication: Bool
    private var fields: [UITextField] = []
    private let passwordMode = UISegmentedControl()
    private var checkingHostKey = false

    var onSave: ((RemoteConnection, String?, Bool?) throws -> Void)?
    var onRemove: (() throws -> Void)?

    private struct FieldSpec {
        let labelKey: String
        let initialValue: String
        let secure: Bool
        let keyboard: UIKeyboardType
    }
    private let specs: [FieldSpec]

    init(connection: RemoteConnection, isExisting: Bool) {
        self.original = connection
        self.isExisting = isExisting
        self.keyAuthentication = connection.scheme == "sftp" && connection.passwordAuthentication != true
        var list: [FieldSpec] = [
            FieldSpec(labelKey: "remote_name", initialValue: connection.name, secure: false, keyboard: .default),
            FieldSpec(labelKey: "remote_host", initialValue: connection.host, secure: false, keyboard: .URL),
            FieldSpec(labelKey: "remote_port", initialValue: String(connection.port), secure: false, keyboard: .numberPad),
            FieldSpec(labelKey: "remote_user", initialValue: connection.user, secure: false, keyboard: .default),
            FieldSpec(labelKey: "remote_root", initialValue: connection.root, secure: false, keyboard: .URL),
            FieldSpec(labelKey: keyAuthentication ? "remote_key" : "remote_password",
                      initialValue: keyAuthentication ? connection.keyPath : "", secure: !keyAuthentication, keyboard: .default)
        ]
        if connection.scheme == "ftps" {
            list.append(FieldSpec(labelKey: "remote_tls_ca", initialValue: connection.tlsCAPath ?? "", secure: false, keyboard: .default))
        }
        self.specs = list
        super.init(style: .insetGrouped)
        title = connection.scheme == "sftp"
            ? (connection.passwordAuthentication == true ? L10n.get("remote_ssh_password") : "SSH – SFTP")
            : connection.scheme.uppercased()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var keyCommands: [UIKeyCommand]? {
        guard presentedViewController == nil else { return [] }
        let esc = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancel))
        esc.wantsPriorityOverSystemBehavior = true
        let save = UIKeyCommand(input: "s", modifierFlags: .command, action: #selector(saveTapped))
        save.wantsPriorityOverSystemBehavior = true
        return [esc, save]
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: L10n.get("cancel"), style: .plain, target: self, action: #selector(cancel))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: L10n.get("settings_save"), style: .done, target: self, action: #selector(saveTapped))
        tableView.accessibilityIdentifier = "RemoteConnectionEditor"
        fields = specs.enumerated().map { index, spec in
            let field = UITextField()
            field.text = spec.initialValue
            field.placeholder = L10n.get(spec.labelKey)
            field.accessibilityLabel = L10n.get(spec.labelKey)
            field.accessibilityIdentifier = "RemoteConnectionField-\(index)"
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            field.keyboardType = spec.keyboard
            field.isSecureTextEntry = spec.secure
            field.textAlignment = .right
            field.clearButtonMode = .whileEditing
            field.translatesAutoresizingMaskIntoConstraints = false
            return field
        }
        if !keyAuthentication {
            passwordMode.insertSegment(withTitle: L10n.get("keep"), at: 0, animated: false)
            passwordMode.insertSegment(withTitle: L10n.get("remote_password_session"), at: 1, animated: false)
            passwordMode.insertSegment(withTitle: L10n.get("remote_password_keychain"), at: 2, animated: false)
            passwordMode.selectedSegmentIndex = isExisting ? 0 : 1
            passwordMode.accessibilityIdentifier = "RemotePasswordStorageMode"
            passwordMode.translatesAutoresizingMaskIntoConstraints = false
        }
    }

    private func buildConnection() -> RemoteConnection {
        var remote = original
        remote.name = fields[0].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        remote.host = fields[1].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        remote.port = Int(fields[2].text ?? "") ?? 0
        remote.user = fields[3].text ?? ""
        let root = fields[4].text ?? "/"
        remote.root = root == "/" ? "/" : root.hasSuffix("/") ? String(root.dropLast()) : root
        if keyAuthentication {
            remote.keyPath = ((fields[5].text ?? "") as NSString).expandingTildeInPath
        }
        if remote.scheme == "ftps", fields.count > 6 {
            let ca = ((fields[6].text ?? "") as NSString).expandingTildeInPath
            remote.tlsCAPath = ca.isEmpty ? nil : ca
        }
        if remote.host != original.host || remote.port != original.port { remote.trustedHostKeys = nil }
        return remote
    }

    private var selectedRememberMode: Bool? {
        guard !keyAuthentication else { return nil }
        switch passwordMode.selectedSegmentIndex {
        case 1: return false
        case 2: return true
        default: return nil
        }
    }

    private func showError(_ error: Error) {
        let alert = UIAlertController(title: L10n.get("connect_to_server"),
            message: HistoryFailure.presentation(error), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    @objc private func cancel() { dismiss(animated: true) }

    @objc private func saveTapped() {
        do {
            try onSave?(buildConnection(), keyAuthentication ? nil : fields[5].text, selectedRememberMode)
            dismiss(animated: true)
        } catch {
            showError(error)
        }
    }

    private func verifyHostKeys() {
        guard !checkingHostKey, let bridge = DesktopBridge.shared else { return }
        let remote = buildConnection()
        do {
            try remote.validate()
            checkingHostKey = true
            tableView.reloadData()
            bridge.remoteHostKeys(try JSONEncoder().encode(remote)) { [weak self] keys, error in
                guard let self else { return }
                self.checkingHostKey = false
                self.tableView.reloadData()
                guard let keys, let fingerprints = try? RemoteConnection.fingerprints(keys), error == nil else {
                    let failure = UIAlertController(title: L10n.get("remote_ssh_failed"), message: nil, preferredStyle: .alert)
                    failure.addAction(UIAlertAction(title: "OK", style: .default))
                    self.present(failure, animated: true)
                    return
                }
                let trust = UIAlertController(title: L10n.get("remote_check_host"),
                    message: remote.host + ":\(remote.port)\n\n" + fingerprints + "\n\n" + L10n.get("remote_trust_help"), preferredStyle: .alert)
                trust.addAction(UIAlertAction(title: L10n.get("remote_trust_save"), style: .default) { [weak self] _ in
                    guard let self else { return }
                    var trusted = remote; trusted.trustedHostKeys = keys
                    do {
                        try self.onSave?(trusted, self.keyAuthentication ? nil : self.fields[5].text, self.selectedRememberMode)
                        self.dismiss(animated: true)
                    } catch { self.showError(error) }
                })
                if !self.keyAuthentication {
                    trust.addAction(UIAlertAction(title: L10n.get("remote_trust_save_keychain"), style: .default) { [weak self] _ in
                        guard let self else { return }
                        var trusted = remote; trusted.trustedHostKeys = keys
                        do {
                            try self.onSave?(trusted, self.fields[5].text, true)
                            self.dismiss(animated: true)
                        } catch { self.showError(error) }
                    })
                }
                trust.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
                self.present(trust, animated: true)
            }
        } catch {
            showError(error)
        }
    }

    private var hasActionsSection: Bool { original.scheme == "sftp" || isExisting }

    override func numberOfSections(in tableView: UITableView) -> Int {
        1 + (keyAuthentication ? 0 : 1) + (hasActionsSection ? 1 : 0)
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 0 else { return nil }
        return L10n.get(original.scheme == "sftp" ? "remote_ssh_help" : original.scheme == "ftp" ? "remote_ftp_help" : "remote_ftps_help")
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == 0 { return specs.count }
        if !keyAuthentication && section == 1 { return 1 }
        return (original.scheme == "sftp" ? 1 : 0) + (isExisting ? 1 : 0)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.selectionStyle = .none
            let label = UILabel()
            label.text = L10n.get(specs[indexPath.row].labelKey)
            label.font = .systemFont(ofSize: 13, weight: .medium)
            label.translatesAutoresizingMaskIntoConstraints = false
            label.setContentHuggingPriority(.required, for: .horizontal)
            let field = fields[indexPath.row]
            cell.contentView.addSubview(label)
            cell.contentView.addSubview(field)
            let isKeyField = keyAuthentication && indexPath.row == 5
            if isKeyField {
                let choose = UIButton(type: .system)
                choose.setImage(UIImage(systemName: "folder"), for: .normal)
                choose.accessibilityLabel = L10n.get("remote_choose_key")
                choose.accessibilityIdentifier = "RemoteChooseKeyButton"
                choose.toolTip = L10n.get("remote_choose_key")
                choose.translatesAutoresizingMaskIntoConstraints = false
                choose.setContentHuggingPriority(.required, for: .horizontal)
                choose.addAction(UIAction { [weak field] _ in
                    DesktopBridge.shared?.chooseCloudConfiguration(title: L10n.get("remote_choose_key")) { url in
                        guard let url else { return }
                        field?.text = url.resolvingSymlinksInPath().path
                    }
                }, for: .touchUpInside)
                cell.contentView.addSubview(choose)
                NSLayoutConstraint.activate([
                    label.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                    label.centerYAnchor.constraint(equalTo: cell.contentView.centerYAnchor),
                    label.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
                    field.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 12),
                    field.trailingAnchor.constraint(equalTo: choose.leadingAnchor, constant: -8),
                    field.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 8),
                    field.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -8),
                    choose.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                    choose.centerYAnchor.constraint(equalTo: cell.contentView.centerYAnchor)
                ])
            } else {
                NSLayoutConstraint.activate([
                    label.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                    label.centerYAnchor.constraint(equalTo: cell.contentView.centerYAnchor),
                    label.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
                    field.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 12),
                    field.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                    field.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 8),
                    field.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -8)
                ])
            }
            return cell
        }
        if !keyAuthentication && indexPath.section == 1 {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.selectionStyle = .none
            cell.contentView.addSubview(passwordMode)
            NSLayoutConstraint.activate([
                passwordMode.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                passwordMode.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                passwordMode.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 8),
                passwordMode.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -8)
            ])
            return cell
        }
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        let isHostKeyRow = original.scheme == "sftp" && indexPath.row == 0
        if isHostKeyRow {
            cell.textLabel?.text = L10n.get("remote_check_host")
            cell.textLabel?.textColor = checkingHostKey ? .secondaryLabel : .systemBlue
            cell.imageView?.image = UIImage(systemName: "checkmark.shield")
            cell.imageView?.tintColor = .systemBlue
            if checkingHostKey {
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.startAnimating()
                cell.accessoryView = spinner
            }
        } else {
            cell.textLabel?.text = L10n.get("media_disconnect")
            cell.textLabel?.textColor = .systemRed
            cell.imageView?.image = UIImage(systemName: "trash")
            cell.imageView?.tintColor = .systemRed
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let actionSection = 1 + (keyAuthentication ? 0 : 1)
        guard indexPath.section == actionSection else { return }
        if original.scheme == "sftp" && indexPath.row == 0 {
            verifyHostKeys()
        } else {
            do {
                try onRemove?()
                dismiss(animated: true)
            } catch {
                showError(error)
            }
        }
    }
}
#endif
