#if targetEnvironment(macCatalyst)
import UIKit
import UniformTypeIdentifiers

@MainActor final class DuplicateSearchController: UIViewController, UITableViewDataSource, UITableViewDelegate, UIDocumentPickerDelegate {
    typealias File = DuplicateSearch.File
    struct Online {
        let title: String
        let profile: CloudConnection?
        let folders: [OneDriveItem]
        let client: any CommanderOnlineClient
        var location: String { profile?.locationPath ?? "onedrive-online" }
        var path: String { title + ":/" + folders.map(\.name).joined(separator: "/") }
    }
    private enum Place {
        case local(URL)
        case online(Online)
        var label: String {
            switch self {
            case .local(let url): return url.path
            case .online(let source): return source.path
            }
        }
        var key: String {
            switch self {
            case .local(let url): return url.standardizedFileURL.absoluteString
            case .online(let source): return source.location + "|" + (source.folders.last?.id ?? "")
            }
        }
    }
    private weak var owner: ViewController?
    private var places = [Place]()
    private var chosen = Set<String>()
    private var scoped = [URL]()
    private var reference: (name: String, file: () async throws -> File)?
    private let scope = UISegmentedControl()
    private let list = UITableView(frame: .zero, style: .insetGrouped)
    private let status = UILabel()
    private let run = UIButton(type: .system)
    private let add = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var result: DuplicateSearch.Result?
    private var task: Task<Void, Never>?
    private var cancel = FileOperationCancellation()
    private static func tr(_ de: String, _ en: String) -> String { L10n.currentLanguage.hasPrefix("de") ? de : en }
    static var menuTitle: String { tr("Duplikate suchen", "Find duplicates") }

    private func insert(_ place: Place, checked: Bool) {
        if !places.contains(where: { $0.key == place.key }) { places.append(place) }
        if checked { chosen.insert(place.key) }
    }
    init(owner: ViewController) {
        self.owner = owner
        super.init(nibName: nil, bundle: nil)
        for case let pane? in [owner.leftPane, owner.rightPane] {
            let active = pane === owner.activePane
            if let browser = pane.onlineBrowser {
                guard let source = browser.duplicateSearchSource else { continue }
                insert(.online(source), checked: active)
                let items = browser.selection.items
                if active, items.count == 1, let item = items.first, !item.isFolder, !item.isOnlineLink {
                    reference = (item.name, { [weak self] in
                        guard let self else { throw CancellationError() }
                        return self.onlineFile(source, item, source.folders)
                    })
                }
            } else if pane.currentDirectory.isPhysicalDirectory() {
                insert(.local(pane.currentDirectory.url), checked: active)
                let items = pane.selectedEntries()
                if active, items.count == 1, let entry = items.first, entry.isPhysical(), !entry.isPhysicalDirectory() {
                    let url = entry.url
                    reference = (entry.name(), { [weak owner] in
                        guard let file = try await Self.localFile(url, owner: owner) else { throw CocoaError(.fileReadUnsupportedScheme) }
                        return file
                    })
                }
            }
        }
        for profile in CloudConnection.load() {
            insert(.online(Online(title: profile.name, profile: profile, folders: [],
                                  client: CloudFileClient.browserClient(profile))), checked: false)
        }
        let id = UserDefaults.commander.string(forKey: "OneDriveApplicationClientID") ??
            Bundle.main.object(forInfoDictionaryKey: "OneDriveClientID") as? String ?? ""
        if OneDriveClient.validClientID(id) {
            insert(.online(Online(title: "OneDrive online", profile: nil, folders: [],
                                  client: OneDriveClient.browserClient(clientID: id))), checked: false)
        }
        preferredContentSize = CGSize(width: 880, height: 740)
        modalPresentationStyle = .formSheet
        isModalInPresentation = true
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        let title = UILabel()
        title.font = .preferredFont(forTextStyle: .title2)
        title.text = Self.menuTitle
        let close = UIButton(type: .system)
        close.setTitle(Self.tr("Schliessen", "Close"), for: .normal)
        close.addTarget(self, action: #selector(closeSheet), for: .touchUpInside)
        let header = UIStackView(arrangedSubviews: [title, spinner, close])
        header.spacing = 14
        if let reference {
            scope.insertSegment(withTitle: Self.tr("Kopien von ", "Copies of ") + reference.name, at: 0, animated: false)
            scope.insertSegment(withTitle: Self.tr("Alle Duplikate", "All duplicates"), at: 1, animated: false)
            scope.selectedSegmentIndex = 0
        }
        status.numberOfLines = 3
        status.font = .preferredFont(forTextStyle: .subheadline)
        status.textColor = .secondaryLabel
        list.dataSource = self; list.delegate = self
        add.setTitle(Self.tr("＋ Ordner oder Laufwerk", "＋ Folder or drive"), for: .normal)
        add.addTarget(self, action: #selector(pick), for: .touchUpInside)
        run.configuration = .filled()
        run.addTarget(self, action: #selector(start), for: .touchUpInside)
        let footer = UIStackView(arrangedSubviews: [add, UIView(), run])
        let stack = UIStackView(arrangedSubviews: [header, scope, status, list, footer])
        stack.axis = .vertical; stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let area = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: area.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: area.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: area.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: area.bottomAnchor, constant: -20)
        ])
        update()
    }
    private func update() {
        let choosing = result == nil && task == nil
        add.isHidden = !choosing
        scope.isHidden = !choosing || reference == nil
        run.isEnabled = !choosing || !chosen.isEmpty
        run.configuration?.title = task != nil ? Self.tr("Abbrechen", "Cancel") :
            (result != nil ? Self.tr("Orte ändern", "Change locations") : Self.menuTitle)
        if choosing {
            status.text = Self.tr("Orte auswählen. Unterordner werden durchsucht. Für den Inhaltsvergleich werden mögliche Cloud-Treffer vorübergehend geladen. Es wird nichts gelöscht.",
                                  "Choose locations. Includes subfolders. Possible cloud matches are downloaded temporarily to compare contents. Nothing is deleted.")
        }
        list.reloadData()
    }
    @objc private func closeSheet() {
        cancel.cancel(); task?.cancel()
        dismiss(animated: true)
    }
    @objc private func pick() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.allowsMultipleSelection = true; picker.delegate = self
        present(picker, animated: true)
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        for url in urls {
            if url.startAccessingSecurityScopedResource() { scoped.append(url) }
            insert(.local(url), checked: true)
        }
        update()
    }

    nonisolated private static func localFile(_ url: URL, owner: ViewController?) async throws -> File? {
        try DuplicateSearch.local(url) { [weak owner] in
            guard let owner, let pane = owner.activePane else { return }
            owner.openLocation(url.deletingLastPathComponent(), in: pane)
        }
    }
    nonisolated private static func localListing(_ url: URL, hidden: Bool, cancel: FileOperationCancellation,
                                                owner: ViewController?) async throws -> DuplicateSearch.Listing {
        let scan = try CommanderTools.scan(url, hidden: hidden, cancel: cancel)
        var listing = DuplicateSearch.Listing(warnings: scan.warnings)
        for entry in scan.entries.values {
            try cancel.check()
            do {
                if let file = try await localFile(entry, owner: owner) { listing.files.append(file) }
            } catch { listing.warnings.append(entry.path + " — " + error.localizedDescription) }
        }
        return listing
    }
    private func onlineFile(_ source: Online, _ item: OneDriveItem, _ parents: [OneDriveItem]) -> File {
        let components = parents.map(\.name)
        let path = source.title + ":/" + (components + [item.name]).joined(separator: "/")
        let client = source.client
        let location = source.location, profile = source.profile
        return DuplicateSearch.online(item, client: client, location: location, path: path) { [weak owner] in
            let session = OnlinePaneSession(location: location, components: components)
            guard session.valid else { return }
            owner?.openOnlineBrowser(remote: nil, cloud: profile, restored: session)
        }
    }

    @objc private func start() {
        if let task {
            cancel.cancel(); task.cancel(); run.isEnabled = false
            status.text = Self.tr("Suche wird beendet …", "Stopping search …")
            return
        }
        if result != nil { result = nil; update(); return }
        cancel = FileOperationCancellation()
        let target = scope.selectedSegmentIndex == 0 ? reference : nil
        let hidden = UserDefaults.commander.bool(forKey: "show_hidden_files")
        spinner.startAnimating()
        task = Task {
            defer {
                task = nil; spinner.stopAnimating(); update()
                list.setContentOffset(.zero, animated: false)
            }
            do {
                var listing = DuplicateSearch.Listing()
                let selected = try await target?.file()
                for place in places where chosen.contains(place.key) {
                    try Task.checkCancellation()
                    status.text = Self.tr("Durchsuche ", "Scanning ") + place.label
                    do {
                        switch place {
                        case .local(let url):
                            let part = try await Self.localListing(url, hidden: hidden, cancel: cancel, owner: owner)
                            listing.files += part.files
                            listing.warnings += part.warnings
                        case .online(let source):
                            guard try source.client.hasSavedLogin() else { throw CocoaError(.fileReadNoPermission) }
                            let entries = try await CommanderOnlineTools.scan(source.client, ancestors: source.folders, hidden: hidden, skipLinks: true) { count in
                                if count % 100 == 0 { self.status.text = source.path + " · \(count)" }
                            }
                            for entry in entries where !entry.item.isFolder && !entry.item.isOnlineLink && entry.item.deleted == nil {
                                listing.files.append(onlineFile(source, entry.item, entry.ancestors))
                            }
                        }
                    } catch {
                        try Task.checkCancellation()
                        listing.warnings.append(place.label + " — " + HistoryFailure.presentation(error))
                    }
                }
                status.text = Self.tr("Vergleiche Inhalte …", "Comparing contents …")
                let found = try await DuplicateSearch.find(listing, reference: selected) { i, n in
                    self.status.text = Self.tr("Inhalt prüfen", "Checking contents") + " · \(i) / \(n)"
                }
                try Task.checkCancellation()
                result = found
                status.text = (found.groups.isEmpty ? Self.tr("Keine Duplikate gefunden", "No duplicates found") :
                    Self.tr("Gruppen mit identischem Inhalt", "Groups with identical contents") + " · \(found.groups.count)  " +
                    Self.tr("– Treffer anklicken, um den Ordner zu öffnen.", "– Select a match to open its folder.")) +
                    (found.warnings.isEmpty ? "" : Self.tr("\nSuche unvollständig", "\nSearch incomplete") + " · \(found.warnings.count)")
            } catch {
                if !Task.isCancelled {
                    result = .init(warnings: [HistoryFailure.presentation(error)])
                    status.text = Self.tr("Suche fehlgeschlagen", "Search failed")
                }
            }
        }
        update()
    }
    func numberOfSections(in tableView: UITableView) -> Int {
        guard let result else { return 1 }
        return result.groups.count + (result.warnings.isEmpty ? 0 : 1)
    }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let result else { return places.count }
        return section < result.groups.count ? result.groups[section].count : result.warnings.count
    }
    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard let result else { return Self.tr("Suchorte", "Locations") + " · \(chosen.count)" }
        guard section < result.groups.count else { return Self.tr("Nicht geprüft", "Not checked") }
        let group = result.groups[section]
        let size = group.first?.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "–"
        return Self.tr("Gruppe ", "Group ") + "\(section + 1) · \(group.count) × \(size)"
    }
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "match") ?? UITableViewCell(style: .subtitle, reuseIdentifier: "match")
        var content = cell.defaultContentConfiguration()
        content.textProperties.numberOfLines = 0
        content.secondaryTextProperties.numberOfLines = 0
        if let result {
            if indexPath.section < result.groups.count {
                let file = result.groups[indexPath.section][indexPath.row]
                content.text = file.name; content.secondaryText = file.path
                content.image = UIImage(systemName: "doc.on.doc")
                cell.accessoryType = .disclosureIndicator
            } else {
                content.text = result.warnings[indexPath.row]
                content.image = UIImage(systemName: "exclamationmark.triangle")
                cell.accessoryType = .none
            }
        } else {
            let place = places[indexPath.row]
            content.text = place.label
            if case .online = place { content.image = UIImage(systemName: "cloud") }
            else { content.image = UIImage(systemName: "folder") }
            cell.accessoryType = chosen.contains(place.key) ? .checkmark : .none
        }
        cell.contentConfiguration = content
        return cell
    }
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard task == nil else { return }
        if let result {
            guard indexPath.section < result.groups.count else { return }
            let file = result.groups[indexPath.section][indexPath.row]
            dismiss(animated: true) { file.reveal() }
        } else {
            let key = places[indexPath.row].key
            if !chosen.insert(key).inserted { chosen.remove(key) }
            update()
        }
    }
}
#endif
