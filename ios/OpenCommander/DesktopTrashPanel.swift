#if targetEnvironment(macCatalyst)
import UIKit
import Darwin

private func trashText(_ de: String, _ en: String) -> String {
    L10n.currentLanguage.hasPrefix("de") ? de : en
}
private func trashBytes(_ count: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
}
private var permanentTitle: String { trashText("Endgültig löschen", "Delete permanently") }
private var cleanupTitle: String { trashText("Datenträger bereinigen", "Clean up drive") }
private var irreversible: String {
    trashText("Ohne Papierkorb. Diese Aktion kann nicht rückgängig gemacht werden.",
              "Bypasses Trash. This action cannot be undone.")
}

private final class DeleteChoice: UIViewController {
    let stack = UIStackView()
    let remember = UISwitch()
    let summary = UILabel()
    var choice: ((Bool, Bool) -> Void)?
    var location = ""
    var names = ""
    var system = false
    var remembered: Bool?
    var canRemember = false
    var immediate = false
    var emergencyOnly = false
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        preferredContentSize = CGSize(width: 475, height: 445)
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        stack.axis = .vertical; stack.spacing = 14; stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 22),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor)
        ])
        func label(_ text: String, _ size: CGFloat, _ lines: Int) -> UILabel {
            let l = UILabel(); l.text = text; l.numberOfLines = lines
            l.font = .systemFont(ofSize: size, weight: size > 18 ? .bold : .regular)
            return l
        }
        stack.addArrangedSubview(label(immediate ? permanentTitle : L10n.get("delete_title"), 22, 2))
        stack.addArrangedSubview(label(names, 15, 3))
        let path = label(location, 13, 1); path.lineBreakMode = .byTruncatingMiddle; path.textColor = .secondaryLabel
        stack.addArrangedSubview(path)
        summary.font = .systemFont(ofSize: 14, weight: .medium); stack.addArrangedSubview(summary)
        if canRemember && !immediate {
            remember.isOn = remembered != nil; remember.accessibilityIdentifier = "RememberTrashChoice"
            let row = UIStackView(arrangedSubviews: [remember, label(trashText("Auswahl für dieses Laufwerk vormerken", "Remember choice for this drive"), 14, 2)])
            row.spacing = 10; row.alignment = .center; stack.addArrangedSubview(row)
        }
        func button(_ text: String, _ action: Bool?) {
            let b = UIButton(type: .system)
            var c = UIButton.Configuration.tinted()
            c.title = text; c.baseForegroundColor = action == true ? .systemRed : .systemBlue
            if let action {
                c.image = UIImage(systemName: action ? "trash.slash" : "trash")
                c.imagePadding = 8
                if remembered == action && !immediate { c.title = "✓ " + text }
            }
            b.configuration = c
            b.accessibilityIdentifier = action.map { $0 ? "DeletePermanent" : "DeleteToTrash" } ?? "CancelDelete"
            b.heightAnchor.constraint(greaterThanOrEqualToConstant: 38).isActive = true
            b.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                let callback = self.choice, save = self.remember.isOn
                self.choice = nil
                self.dismiss(animated: true) { if let action { callback?(action, save) } }
            }, for: .touchUpInside)
            stack.addArrangedSubview(b)
        }
        if !immediate {
            button(L10n.get(system ? "system_trash_title" : "private_trash_title"), false)
        }
        if !emergencyOnly {
            button(permanentTitle, true)
            let warning = label(irreversible, 13, 3); warning.textColor = .secondaryLabel
            stack.addArrangedSubview(warning)
        }
        button(L10n.get("cancel"), nil)
    }
    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(close))]
    }
    @objc private func close() { dismiss(animated: true) }
}

extension ViewController {
    @objc func askForPermanentDelete() { presentDeleteSelection(permanent: true) }

    func chooseDeletion(_ sources: [FileEntry], permanent: Bool) {
        let urls = sources.map(\.url)
        guard !urls.contains(where: { HostFileSystem.needsOnlineTrash($0) || SafeFileOperations.providerLocation($0) }) else {
            enqueueOperationNotice(title: L10n.get("trash"), message: L10n.get("cloud_trash_open_online"))
            return
        }
        guard presentedViewController == nil, !urls.isEmpty else { return }
        let paths = Set(urls.map { $0.deletingLastPathComponent().path })
        let chooser = DeleteChoice()
        chooser.modalPresentationStyle = .formSheet
        chooser.location = paths.count == 1 ? paths.first! : trashText("Mehrere Orte", "Multiple locations")
        chooser.names = FileConfirmationSummary.message(for: sources) { $0.name() }
        chooser.summary.text = String(format: L10n.get("delete_message"), urls.count)
        let network = urls.contains { NASExclusiveCopy.isSMB($0.deletingLastPathComponent()) || HostFileSystem.usesPrivateWebDAVTrash($0) }
        chooser.system = !network
        chooser.emergencyOnly = operationInProgress
        chooser.immediate = permanent && !operationInProgress
        let parent = urls[0].deletingLastPathComponent()
        let volume = paths.count == 1 ? try? NASExclusiveCopy.volume(parent) : nil
        let pref = volume.flatMap { id -> String? in
            guard UUID(uuidString: id) != nil || id.hasPrefix("ntfs:") || id.hasPrefix("partition:") else { return nil }
            return "OpenCommander.delete.choice." + id
        }
        chooser.canRemember = pref != nil
        chooser.remembered = pref.flatMap { UserDefaults.commander.object(forKey: $0) as? Bool }
        let system = chooser.system, direct = chooser.immediate
        let identities = urls.map { try? DesktopTrash.Identity.read($0) }
        chooser.choice = { [weak self] erase, remember in
            guard let self else { return }
            guard zip(urls, identities).allSatisfy({ url, expected in
                expected != nil && (try? DesktopTrash.Identity.read(url)) == expected
            }) else {
                self.enqueueOperationNotice(title: L10n.get("delete_button"), message: L10n.get("transfer_delete_changed"))
                return
            }
            func savePreference() {
                guard let pref, !direct else { return }
                if remember { UserDefaults.commander.set(erase, forKey: pref) }
                else { UserDefaults.commander.removeObject(forKey: pref) }
            }
            if !erase {
                savePreference()
                self.enqueueDesktopDeletion(sources: sources, toTrash: system, confirmedIdentities: identities) { _ in }
                return
            }
            self.preparePermanentDeletion(urls, identities: identities, confirmed: savePreference)
        }
        present(chooser, animated: true)
        Task { [weak chooser] in
            let size = await Task.detached(priority: .utility) { () -> Int64? in
                try? urls.reduce(Int64(0)) { total, url in
                    let id = try DesktopTrash.Identity.read(url)
                    return total + (try DesktopTrash.measure(url, device: id.device, protect: false, allocated: false))
                }
            }.value
            if let size { chooser?.summary.text = "\(urls.count) · " + trashBytes(size) }
        }
    }

    private func preparePermanentDeletion(_ urls: [URL], identities: [DesktopTrash.Identity?], confirmed: @escaping () -> Void) {
        guard !operationInProgress, allowTransferPaths(writing: urls) else { return }
        showProgress(permanentTitle, progress: 0, indeterminate: true)
        Task {
            do {
                let entries = try await Task.detached(priority: .userInitiated) {
                    try zip(urls, identities).map { url, expected in
                        let entry = try DesktopTrash.Selection(url)
                        guard entry.identity == expected else { throw DurableFileCopy.Failure.changedSource }
                        return entry
                    }
                }.value
                finishProgress(L10n.get("ready"))
                let size = trashBytes(entries.reduce(0) { $0 + $1.bytes })
                let alert = UIAlertController(title: permanentTitle + "?", message: FileConfirmationSummary.message(for: urls) { $0.lastPathComponent } + "\n\n\(urls.count) · \(size)\n" + irreversible, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
                alert.addAction(UIAlertAction(title: permanentTitle, style: .destructive) { [weak self] _ in
                    confirmed()
                    self?.performTrashWork(paths: urls, title: permanentTitle) {
                        for entry in entries { try entry.remove() }
                    }
                })
                present(alert, animated: true)
            } catch {
                finishProgress(error.localizedDescription)
                enqueueOperationNotice(title: permanentTitle, message: error.localizedDescription + "\n" + trashText("Geschützte Wiederherstellungsordner werden nicht gelöscht.", "Protected recovery folders are never erased."))
            }
        }
    }

    func performTrashWork(paths: [URL], title: String, action: @escaping () throws -> Void) {
        guard !operationInProgress, allowTransferPaths(writing: paths), let coordinator = transferCoordinator else { return }
        let key = CommanderTransferCoordinator.Key(owner: .local, id: UUID())
        guard coordinator.acquire(key, claim: .init(local: CommanderLocalReservation(writing: paths))) else {
            updateGlobalStatus(L10n.get("transfer_paths_busy")); return
        }
        showProgress(title, progress: 0, indeterminate: true)
        Task {
            defer { coordinator.release(key) }
            let error = await Task.detached(priority: .userInitiated) { () -> String? in
                do { try action(); return nil } catch { return error.localizedDescription }
            }.value
            persistOperationHistory()
            rebuildHistoryPanel()
            refreshAllPanes(clearSelectionIn: [leftPane, rightPane].compactMap { $0 })
            finishProgress(error ?? L10n.get("ready"))
            if let error { enqueueOperationNotice(title: title, message: error) }
        }
    }
}
#endif

#if targetEnvironment(macCatalyst)
extension ViewController {
    func showTrashPanel(cleanup: Bool = false) {
        guard presentedViewController == nil, !operationInProgress else { return }
        let panel = DesktopTrashPanel(style: .insetGrouped)
        panel.host = self; panel.cleanup = cleanup
        let nav = UINavigationController(rootViewController: panel)
        nav.modalPresentationStyle = .formSheet
        nav.preferredContentSize = CGSize(width: 740, height: 540)
        present(nav, animated: true)
    }
}

private final class DesktopTrashPanel: UITableViewController {
    weak var host: ViewController?
    var cleanup = false
    private struct Row {
        let record: FileUndoRecord
        let bytes: Int64
    }
    private var rows: [Row] = []
    private var emptyStages: [DurableTransferQueue.Job] = []
    private let status = UILabel()
    private var ready = false
    private var emptyButton: UIBarButtonItem!
    private var cleanButton: UIBarButtonItem!
    private var emptyTitle: String { trashText("Angezeigte Einträge leeren", "Empty listed items") }
    override func viewDidLoad() {
        super.viewDidLoad()
        title = cleanup ? cleanupTitle : L10n.get("trash")
        tableView.accessibilityIdentifier = "TrashContents"
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: L10n.get("settings_done"), primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        emptyButton = UIBarButtonItem(image: UIImage(systemName: "trash.slash"), primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            self.confirm(self.rows, restore: false)
        })
        emptyButton.accessibilityLabel = emptyTitle; emptyButton.isEnabled = false
        cleanButton = UIBarButtonItem(image: UIImage(systemName: "externaldrive.badge.minus"), primaryAction: UIAction { [weak self] _ in self?.clean() })
        cleanButton.accessibilityLabel = cleanupTitle; cleanButton.isEnabled = false
        navigationItem.rightBarButtonItems = [emptyButton, cleanButton]
        status.font = .preferredFont(forTextStyle: .headline); status.numberOfLines = 2
        status.text = trashText("Papierkorb wird geprüft …", "Checking Trash …")
        let system = UIButton(type: .system)
        system.setTitle(L10n.get("system_trash_title") + " ↗", for: .normal)
        system.addAction(UIAction { _ in
            if let url = URL(string: "trash://") { DesktopBridge.shared?.openFile(url, application: nil) { _,_ in } }
        }, for: .touchUpInside)
        let services = UIButton(type: .system)
        services.setTitle(trashText("Online-Papierkörbe", "Online trash") + " ▾", for: .normal)
        let sites = [("OneDrive","https://onedrive.live.com/recycle"), ("Google Drive","https://drive.google.com/drive/trash"), ("Dropbox","https://www.dropbox.com/deleted_files"), ("iCloud","https://www.icloud.com/iclouddrive/#/recently_deleted"), ("pCloud","https://my.pcloud.com/#page=trash")]
        services.menu = UIMenu(children: sites.map { name, address in UIAction(title: name + " ↗") { _ in
            guard let url = URL(string: address) else { return }
            UIApplication.shared.open(url)
        } })
        services.showsMenuAsPrimaryAction = true
        let links = UIStackView(arrangedSubviews: [system, services, UIView()]); links.spacing = 20
        let header = UIStackView(arrangedSubviews: [status,links]); header.axis = .vertical
        header.frame = CGRect(x: 0,y: 0,width: 650,height: 84)
        header.isLayoutMarginsRelativeArrangement = true
        header.layoutMargins = UIEdgeInsets(top: 8,left: 18,bottom: 4,right: 18)
        tableView.tableHeaderView = header
        guard let host else { return }
        let records = host.operationHistory.flatMap { op -> [FileUndoRecord] in
            guard case .delete(let files) = op else { return [] }
            return files.filter { !$0.completed && $0.deletionBatchID != nil && $0.deletionToSystemTrash != nil }
        }
        let jobs = host.transferJobs.filter { $0.isDeletion && $0.state == .completed && $0.historyCommitted == true }
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                let items = records.compactMap { record -> Row? in
                    guard let id = try? DesktopTrash.Identity.read(record.destination),
                          let bytes = try? DesktopTrash.measure(record.destination, device: id.device, protect: false, allocated: false) else { return nil }
                    return Row(record: record, bytes: bytes)
                }.sorted { $0.record.createdAt > $1.record.createdAt }
                return (items, jobs.filter { (try? DurableTransferQueue.emptyTrashStage($0, remove: false)) == true })
            }.value
            guard let self else { return }
            self.rows = result.0; self.emptyStages = result.1
            self.ready = true
            self.emptyButton.isEnabled = !self.rows.isEmpty
            self.cleanButton.isEnabled = !self.emptyStages.isEmpty
            self.status.text = "\(self.rows.count) · " + trashBytes(self.rows.reduce(0) { $0 + $1.bytes }) + "   " +
                trashText("Leere Hilfsordner", "Empty support folders") + " · \(self.emptyStages.count)"
            self.tableView.reloadData()
        }
    }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard ready else { return nil }
        return trashText("Angezeigt werden erreichbare Löschungen aus der OpenCommander-Historie. Tippe auf einen Eintrag zum Wiederherstellen oder endgültigen Löschen. Über das Laufwerksymbol lassen sich ausschliesslich geprüfte, leere Hilfsordner entfernen.",
                         "Lists accessible deletions in OpenCommander history. Select an item to restore or permanently delete it. The drive button removes only verified empty support folders.")
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = rows[indexPath.row], file = row.record
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.text = file.source.lastPathComponent
        cell.textLabel?.lineBreakMode = .byTruncatingMiddle
        cell.detailTextLabel?.numberOfLines = 3
        cell.detailTextLabel?.text = file.source.deletingLastPathComponent().path + "\n" +
            DateFormatter.localizedString(from: file.createdAt, dateStyle: .medium, timeStyle: .short) +
            " · " + trashBytes(row.bytes) + " · " + L10n.get(file.deletionToSystemTrash == true ? "system_trash_title" : "private_trash_title")
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.imageView?.image = UIImage(systemName: "trash")
        cell.accessoryType = .disclosureIndicator
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let row = rows[indexPath.row]
        let alert = UIAlertController(title: FileConfirmationSummary.name(row.record.source.lastPathComponent),
            message: trashBytes(row.bytes), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: trashText("Wiederherstellen", "Restore"), style: .default) { [weak self] _ in self?.confirm([row], restore: true) })
        alert.addAction(UIAlertAction(title: permanentTitle, style: .destructive) { [weak self] _ in self?.confirm([row], restore: false) })
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        present(alert, animated: true)
    }
    private func confirm(_ selection: [Row], restore: Bool) {
        guard !selection.isEmpty, let host else { return }
        let title = restore ? trashText("Wiederherstellen", "Restore") : permanentTitle
        let files = selection.map(\.record)
        let run = { [weak self] in
            self?.dismiss(animated: true) {
                host.performTrashWork(paths: files.flatMap { restore ? [$0.source, $0.destination] : [$0.destination] }, title: title) {
                    for file in files {
                        try DesktopTrash.validate(file)
                        if restore { try file.undo(move: true) }
                        else {
                            let selected = try DesktopTrash.Selection(file.destination, recovery: true)
                            try DesktopTrash.validate(file)
                            try selected.remove()
                            try file.markTrashPurged()
                        }
                    }
                }
            }
        }
        if restore { run(); return }
        let message = FileConfirmationSummary.message(for: files) { $0.source.lastPathComponent } + "\n\n" +
            trashBytes(selection.reduce(0) { $0 + $1.bytes }) + "\n" + irreversible
        let alert = UIAlertController(title: selection.count > 1 ? emptyTitle : title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: title, style: .destructive) { _ in run() })
        present(alert, animated: true)
    }
    private func clean() {
        guard !emptyStages.isEmpty, let host else { return }
        let jobs = emptyStages
        let alert = UIAlertController(title: cleanupTitle, message: trashText("Nur leere Hilfsordner abgeschlossener Löschungen entfernen? Gelöschte Dateien bleiben im Papierkorb.", "Remove only empty support folders from finished deletions? Trashed files will remain in Trash.") + "\n\(jobs.count)", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: cleanupTitle, style: .destructive) { [weak self] _ in
            self?.dismiss(animated: true) {
                host.performTrashWork(paths: jobs.compactMap { $0.staging.map { URL(fileURLWithPath: $0) } }, title: cleanupTitle) {
                    for job in jobs { _ = try DurableTransferQueue.emptyTrashStage(job, remove: true) }
                }
            }
        })
        present(alert, animated: true)
    }
}
#endif
