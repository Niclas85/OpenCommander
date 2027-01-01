#if targetEnvironment(macCatalyst)
import UIKit

@MainActor enum MCPAccess {
    static let box = MCPMailbox(root: HostFileSystem.homeDirectory.appendingPathComponent("Library/Application Support/OpenCommander/MCP"))
    static var available: Bool {
        CommanderProfile.alternate == nil && Bundle.main.bundleIdentifier == "com.github.niklaus85.OpenCommander"
        && !CommanderRuntimeHooks.isMacUITestHost
    }
    static var oneDriveID: String {
        UserDefaults.commander.string(forKey: "OneDriveApplicationClientID")
        ?? Bundle.main.object(forInfoDictionaryKey: "OneDriveClientID") as? String ?? ""
    }
    static func child(_ name: String, in rows: [OneDriveItem]) throws -> OneDriveItem {
        let found = rows.filter { $0.name.lowercased() == name.lowercased() }
        guard found.count == 1, let item = found.first, item.name == name, item.deleted == nil,
              !item.isOnlineLink else { throw MCPMailbox.Problem.denied }
        return item
    }
    static func grantLocal(_ url: URL, write: Bool, move: Bool) throws {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let home = HostFileSystem.homeDirectory.resolvingSymlinksInPath().path
        let library = home + "/Library"
        let sync = [library + "/CloudStorage/", library + "/Mobile Documents/"]
        let synced = sync.contains { path.hasPrefix($0) }
        var st = stat()
        guard available, path.hasPrefix("/"), path != "/", path != home,
              !home.hasPrefix(path + "/"), path != library,
              !path.hasPrefix(library + "/") || synced, !synced || !move,
              lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { throw MCPMailbox.Problem.denied }
        let id = UUID().uuidString
        let location = MCPMailbox.Location(id: id, name: "App-Local-" + id.prefix(6), provider: "filesystem",
            write: write, folder: path, device: String(st.st_dev), inode: String(st.st_ino), move: move)
        try box.add(location) { _ in throw MCPMailbox.Problem.denied }
    }
    static func grant(profile: CloudConnection?, folder: String, write: Bool) async throws {
        guard available, CloudConnection.validName(folder) else { throw MCPMailbox.Problem.denied }
        let client: any CommanderOnlineClient
        let endpoint = oneDriveID
        if let profile { client = CloudFileClient.browserClient(profile) }
        else { client = OneDriveClient.browserClient(clientID: endpoint) }
        let identity = try await client.accountIdentity()
        func resolveRoot() async throws -> OneDriveItem {
            if let cloud = client as? CloudFileClient { return try await cloud.mcpGrantRoot(named: folder) }
            return try child(folder, in: try await client.toolChildren(of: nil))
        }
        let base = try await resolveRoot()
        guard base.isFolder else { throw MCPMailbox.Problem.denied }
        let id = UUID().uuidString
        let provider = profile?.kind ?? "onedrive"
        let location = MCPMailbox.Location(id: id, name: "App-" + provider + "-" + id.prefix(6), provider: provider, write: write)
        try box.add(location) { request in
            guard available, profile.map({ CloudConnection.load().contains($0) }) ?? (endpoint == oneDriveID),
                  try await client.accountIdentity() == identity else { throw MCPMailbox.Problem.denied }
            var parent = try await resolveRoot()
            guard parent.isFolder, parent.id == base.id else { throw MCPMailbox.Problem.denied }
            var path = request.path.split(separator: "/").map(String.init)
            let name = request.op == "list" ? "" : path.removeLast()
            for component in path {
                parent = try child(component, in: try await client.toolChildren(of: parent.id))
                guard parent.isFolder else { throw MCPMailbox.Problem.denied }
            }
            let rows = try await client.toolChildren(of: parent.id)
            guard box.allowed(request) else { throw MCPMailbox.Problem.denied }
            if request.op == "list" {
                guard rows.count <= 10000 else { throw MCPMailbox.Problem.denied }
                return MCPMailbox.Reply(items: rows.map {
                    MCPMailbox.Item(name: $0.name, type: $0.isOnlineLink || $0.deleted != nil ? "blocked" : ($0.isFolder ? "directory" : "file"),
                                    size: $0.size, modified: $0.lastModifiedDateTime)
                })
            }
            let limit = 8 * 1024 * 1024
            if request.op == "read" {
                let item = try child(name, in: rows)
                guard !item.isFolder, let size = item.size, size >= 0, size <= Int64(limit) else { throw MCPMailbox.Problem.denied }
                let url = try await client.downloadPreview(item, limits: OnlinePreviewLimits(maximumBytes: Int64(limit), timeout: 90, stallTimeout: 30, requiresListedVersion: true))
                let directory = url.deletingLastPathComponent()
                defer {
                    if directory.lastPathComponent.hasPrefix("OpenCommander-Remote-") || directory.lastPathComponent.hasPrefix("OpenCommander-OneDrive-") {
                        try? FileManager.default.removeItem(at: url)
                        try? FileManager.default.removeItem(at: directory)
                    }
                }
                let data = try Data(contentsOf: url)
                guard data.count == size else { throw MCPMailbox.Problem.denied }
                return MCPMailbox.Reply(data: data)
            }
            guard write, client.validFileName(name), !rows.contains(where: { $0.name.lowercased() == name.lowercased() }),
                  let controller = (UIApplication.shared.delegate as? AppDelegate)?.window?.rootViewController as? ViewController else { throw MCPMailbox.Problem.denied }
            try await controller.withOnlineCreation(client: client, parent: parent.id, name: name) {
                guard box.allowed(request), try await client.accountIdentity() == identity, box.allowed(request) else { throw MCPMailbox.Problem.denied }
                if request.op == "mkdir" {
                    try await client.createFolder(name, parent: parent.id)
                } else {
                    guard request.op == "create", let data = request.data, data.count <= limit else { throw MCPMailbox.Problem.denied }
                    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                    defer { try? FileManager.default.removeItem(at: temp) }
                    let file = temp.appendingPathComponent(name)
                    try data.write(to: file, options: .withoutOverwriting)
                    try await client.upload(file, parent: parent.id)
                }
            }
            return MCPMailbox.Reply()
        }
    }
}

extension DesktopLocationSettingsViewController {
    private func labelMCP(_ de: String, _ en: String) -> String { L10n.currentLanguage.hasPrefix("de") ? de : en }
    func mcpButton() -> UIBarButtonItem {
        UIBarButtonItem(title: "MCP", primaryAction: UIAction { [weak self] _ in self?.showMCP() })
    }
    private func showMCP() {
        let dialog = UIAlertController(title: "OpenCommander MCP",
            message: labelMCP("Ordner für lokale MCP-Clients bis zum Beenden der App freigeben. Aktive Freigaben zum Sperren anklicken.",
                              "Share folders with local MCP clients until you quit. Select an active grant to revoke it."), preferredStyle: .alert)
        for place in MCPAccess.box.locations {
            dialog.addAction(UIAlertAction(title: labelMCP("Sperren", "Revoke") + " · " + place.name + (place.move ? " (R/W/M)" : (place.write ? " (R/W)" : " (R)")), style: .destructive) { _ in MCPAccess.box.revoke(place.id) })
        }
        dialog.addAction(UIAlertAction(title: labelMCP("Ordner auswählen …", "Choose folder …"), style: .default) { [weak self] _ in
            self?.chooseFolder { [weak self] url in
                guard let self, let url else { return }
                self.confirmMCPFolder(url)
            }
        })
        if OneDriveClient.validClientID(MCPAccess.oneDriveID) {
            dialog.addAction(UIAlertAction(title: "OneDrive", style: .default) { [weak self] _ in self?.configureMCP(nil) })
        }
        for profile in CloudConnection.load() {
            dialog.addAction(UIAlertAction(title: profile.name, style: .default) { [weak self] _ in self?.configureMCP(profile) })
        }
        dialog.addAction(UIAlertAction(title: L10n.get("settings_done"), style: .cancel))
        present(dialog, animated: true)
    }
    private func confirmMCPFolder(_ url: URL) {
        let dialog = UIAlertController(title: "MCP", message: url.path + "\n" + labelMCP(
            "Alle Unterordner für lokale MCP-Clients bis zum Beenden freigeben. Nur einen vertrauenswürdigen Arbeitsordner wählen.",
            "Includes subfolders for local MCP clients until quit. Choose a trusted working folder only."), preferredStyle: .alert)
        for (mode, title) in [labelMCP("Nur lesen", "Read only"), labelMCP("Lesen und anlegen", "Read and create"),
                             labelMCP("Auch Dateien verschieben", "Also move files")].enumerated() {
            if mode == 2 && url.path.contains("/Library/") { continue }
            dialog.addAction(UIAlertAction(title: title, style: mode == 2 ? .destructive : .default) { [weak self] _ in
                do {
                    try MCPAccess.grantLocal(url, write: mode > 0, move: mode == 2)
                    self?.showMCP()
                } catch {
                    let alert = UIAlertController(title: "MCP", message: self?.labelMCP("Ordner nicht freigegeben. Bitte einen Unterordner auswählen.", "Folder not shared. Select a subfolder."), preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "OK", style: .default))
                    self?.present(alert, animated: true)
                }
            })
        }
        dialog.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        present(dialog, animated: true)
    }
    private func configureMCP(_ profile: CloudConnection?) {
        let dialog = UIAlertController(title: profile?.name ?? "OneDrive",
            message: labelMCP("Name eines bestehenden Ordners auf oberster Ebene. Alle Unterordner sind eingeschlossen. Bis 8 MiB je Datei. Kein Löschen.",
                              "Name an existing top-level folder. Includes all subfolders. Up to 8 MiB per file. No deletion."), preferredStyle: .alert)
        dialog.addTextField { $0.text = "OpenCommander-MCP" }
        for write in [false,true] {
            let title = write ? labelMCP("Lesen und neu anlegen", "Read and create") : labelMCP("Nur lesen", "Read only")
            dialog.addAction(UIAlertAction(title: title, style: .default) { [weak self, weak dialog] _ in
                guard let folder = dialog?.textFields?.first?.text else { return }
                Task { @MainActor in
                    do {
                        try await MCPAccess.grant(profile: profile, folder: folder, write: write)
                        self?.showMCP()
                    } catch {
                        guard let self else { return }
                        let msg = self.labelMCP("Zugriff fehlgeschlagen. Verbindung und eindeutigen Ordnernamen prüfen.", "Access failed. Check the connection and unique folder name.")
                        let alert = UIAlertController(title: "MCP", message: msg, preferredStyle: .alert)
                        alert.addAction(UIAlertAction(title: "OK", style: .default))
                        self.present(alert, animated: true)
                    }
                }
            })
        }
        dialog.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        present(dialog, animated: true)
    }
}
#endif
