#if targetEnvironment(macCatalyst)
import UIKit
import UniformTypeIdentifiers
import ZIPFoundation
#if DEBUG
import CryptoKit
#endif

private final class OneDriveCell: UITableViewCell {
    var activateEntry: (() -> Void)?
    var thumbnailRequest: UUID?
    weak var thumbnailIcon: UIImageView?
    override func accessibilityActivate() -> Bool {
        guard let activateEntry else { return false }
        activateEntry(); return true
    }
}

/// A detached source browser is no longer retained by a visible pane. Keep its
/// export delegate alive until the system picker completes or is cancelled.
private final class OnlineOperationDocumentPicker: UIDocumentPickerViewController {
    var operationOwner: UIViewController?
}

private struct OnlineConflictAction {
    let title: String
    let identifier: String
    var destructive = false
    let choose: () -> Void
}

/// Keep all conflict choices inside the app's accessible, keyboard-operable
/// hierarchy. Return initially chooses Keep Both, never destructive Replace.
private final class OnlineConflictController: UIViewController, UIAdaptivePresentationControllerDelegate {
    private let heading: String
    private let explanation: String
    private let choices: [OnlineConflictAction]
    private let cancel: () -> Void
    private var buttons: [UIButton] = []
    private var selected: Int
    init(title: String, message: String, choices: [OnlineConflictAction], cancel: @escaping () -> Void) {
        heading = title; explanation = message; self.choices = choices; self.cancel = cancel
        selected = choices.firstIndex { $0.identifier == "OnlineConflictKeepBoth" } ?? 0
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .formSheet
        preferredContentSize = CGSize(width: 520, height: 420)
        isModalInPresentation = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override var canBecomeFirstResponder: Bool { true }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "OnlineConflictDialog"
        view.backgroundColor = .systemBackground
        let title = UILabel(); title.text = heading; title.numberOfLines = 0
        title.font = .preferredFont(forTextStyle: .headline)
        title.accessibilityIdentifier = "OnlineConflictTitle"
        let message = UITextView(); message.text = explanation; message.isEditable = false
        message.font = .systemFont(ofSize: 14); message.backgroundColor = .clear
        message.accessibilityIdentifier = "OnlineConflictMessage"
        let actions = UIStackView(); actions.axis = .vertical; actions.spacing = 8
        for choice in choices {
            let button = UIButton(type: .system)
            button.setTitle(choice.title, for: .normal)
            button.accessibilityIdentifier = choice.identifier
            button.setTitleColor(choice.destructive ? .systemRed : .label, for: .normal)
            button.backgroundColor = .secondarySystemBackground
            button.layer.cornerRadius = 6; button.layer.borderWidth = 1
            button.heightAnchor.constraint(equalToConstant: 36).isActive = true
            button.addAction(UIAction { _ in choice.choose() }, for: .touchUpInside)
            buttons.append(button); actions.addArrangedSubview(button)
        }
        let stack = UIStackView(arrangedSubviews: [title, message, actions])
        stack.axis = .vertical; stack.spacing = 12; stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -20),
            message.heightAnchor.constraint(greaterThanOrEqualToConstant: 90)
        ])
        updateChoiceFocus()
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        presentationController?.delegate = self
        becomeFirstResponder(); updateChoiceFocus()
    }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { cancel() }
    override var keyCommands: [UIKeyCommand]? {
        func key(_ input: String, _ flags: UIKeyModifierFlags = [], _ action: Selector) -> UIKeyCommand {
            let command = UIKeyCommand(input: input, modifierFlags: flags, action: action)
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
        return [key(UIKeyCommand.inputEscape, [], #selector(cancelChoice)),
                key("\r", [], #selector(activateChoice)), key(" ", [], #selector(activateChoice)),
                key("\t", [], #selector(nextChoice)), key("\t", .shift, #selector(previousChoice)),
                key(UIKeyCommand.inputDownArrow, [], #selector(nextChoice)),
                key(UIKeyCommand.inputUpArrow, [], #selector(previousChoice))]
    }
    private func updateChoiceFocus() {
        for (index, button) in buttons.enumerated() {
            button.isSelected = index == selected
            button.layer.borderColor = (index == selected ? UIColor.systemBlue : .separator).cgColor
            button.layer.borderWidth = index == selected ? 2 : 1
        }
    }
    @objc private func nextChoice() { selected = (selected + 1) % choices.count; updateChoiceFocus() }
    @objc private func previousChoice() { selected = (selected + choices.count - 1) % choices.count; updateChoiceFocus() }
    @objc private func activateChoice() { choices[selected].choose() }
    @objc private func cancelChoice() { cancel() }
}
@MainActor final class OneDriveSelection {
    private static var native: [String: OneDriveSelection] = [:]
    static func resolve(_ item: UIDragItem) -> OneDriveSelection? {
        if let selection = item.localObject as? OneDriveSelection { return selection }
        return item.itemProvider.registeredTypeIdentifiers.compactMap { native[$0] }.first
    }
    func registerNative() -> String {
        let token = "org.opencommander.online-drag." + UUID().uuidString.lowercased()
        Self.native[token] = self
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) { Self.native.removeValue(forKey: token) }
        return token
    }
    static func nativeSelection(_ token: String) -> OneDriveSelection? { native[token] }
    let browser: OneDriveBrowser
    let items: [OneDriveItem]
    let generation: UUID
    private(set) var isHandledInternally = false
    var parentID: String?
    init(browser: OneDriveBrowser, items: [OneDriveItem], generation: UUID) {
        self.browser = browser; self.items = items; self.generation = generation
        self.parentID = browser.currentParentID
    }
    func claimInternalDrop() { isHandledInternally = true }
}

/// Embedded in a commander pane; remote items never become local FileEntry paths.
@MainActor final class OneDriveBrowser: UIViewController, UITableViewDataSource, UITableViewDelegate, UIDocumentPickerDelegate {
    private let nativeDragSourceID = UUID().uuidString
    private var nativeExportCount = 0
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        configureNativeDrag()
        requestVisibleThumbnails()
    }
    private func configureNativeDrag() {
        CommanderDragDiagnostics.event("native drag bridge available \(DesktopBridge.shared != nil)")
        DesktopBridge.shared?.registerOnlineDragSource(nativeDragSourceID, items: { [weak self] point in
            CommanderDragDiagnostics.event("native online hit test \(point)")
            guard let self, let client = self.client, self.view.window?.isKeyWindow == true, !self.busy, self.authenticated,
                  self.presentedViewController == nil, self.commander?.operationInProgress != true else { return nil }
            let point = CGPoint(x: point.x * self.view.window!.bounds.width, y: point.y * self.view.window!.bounds.height)
            for list in [self.tableView, self.treeView] {
                let local = list.convert(point, from: self.view.window)
                guard CommanderVisibleHit.contains(local, in: list), let index = list.indexPathForRow(at: local) else { continue }
                let items: [OneDriveItem]
                let parentID: String?
                if list === self.treeView {
                    guard self.treeRows.indices.contains(index.row), let item = self.treeRows[index.row].last else { return nil }
                    items = [item]
                    parentID = self.treeRows[index.row].dropLast().last?.id
                } else {
                    guard self.visibleItems.indices.contains(index.row) else { return nil }
                    let item = self.visibleItems[index.row]
                    items = self.selectedIDs.contains(item.id) ? self.selectedItems : [item]
                    parentID = self.folders.last?.id
                }
                let generation = self.generation
                return { [weak self] in
                    guard let self, self.generation == generation, self.client === client,
                          items.allSatisfy({ client.validFileName($0.name) }) else { return [] }
                    CommanderDragDiagnostics.event("native online drag snapshot \(items.count)")
                    return items.map { item in
                        let selection = OneDriveSelection(browser: self, items: [item], generation: generation)
                        selection.parentID = parentID
                        let type = item.isFolder ? UTType.folder : (UTType(filenameExtension: (item.name as NSString).pathExtension) ?? .data)
                        return ["token": selection.registerNative(), "name": item.name, "type": type.identifier]
                    }
                }
            }
            return nil
        }, write: { token, destination, completion in
            guard let selection = OneDriveSelection.nativeSelection(token), let item = selection.items.first else {
                completion(FileDropTransfer.error("The online drag expired. Please drag the file again.")); return
            }
            Task { @MainActor in
                do {
                    // Catalyst also requests a Finder promise for local drops.
                    // The receiving pane has already claimed these selections.
                    guard !selection.isHandledInternally else { completion(CocoaError(.userCancelled) as NSError); return }
                    let browser = selection.browser
                    guard selection.generation == browser.generation, let client = browser.client else { throw CloudConnection.failure("cloud_config_changed") }
                    browser.nativeExportCount += 1
                    browser.updateNavigation()
                    defer {
                        browser.nativeExportCount -= 1
                        browser.updateNavigation()
                    }
                    let downloaded = try await client.downloadTree(item)
                    defer { try? FileManager.default.removeItem(at: downloaded.deletingLastPathComponent()) }
                    guard selection.generation == browser.generation else { throw CloudConnection.failure("cloud_config_changed") }
                    try await Task.detached {
                        // Publish the promised name only after the copy succeeds.
                        _ = try SafeFileOperations.copyReplacing(source: downloaded, destination: destination, replace: false)
                    }.value
                    CommanderDragDiagnostics.event("native online promise completed")
                    completion(nil)
                } catch { completion(error as NSError) }
            }
        })
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        cancelThumbnails()
        DesktopBridge.shared?.removeOnlineDragSource(nativeDragSourceID)
    }
    let tableView = CommanderSelectionTableView(frame: .zero, style: .plain)
    private let treeView = CommanderTreeTableView(frame: .zero, style: .plain)
    private var refreshControl: UIRefreshControl?
    private let pathLabel = UILabel()
    private let countLabel = UILabel()
    private let loadingIndicator = UIActivityIndicatorView(style: .medium)
    private var directoryMenu: CommanderDirectoryMenu?
    private weak var treeColumn: UIStackView?
    private weak var filesColumn: UIStackView?
    private weak var treeHeader: UILabel?
    private weak var filesHeader: UILabel?
    private weak var accentLine: UIView?
    private weak var treeDivider: UIView?
    private weak var closeButton: UIButton?
    private weak var columnHeader: CommanderColumnHeader?
    private let remoteProfile: RemoteConnection?
    private let cloudProfile: CloudConnection?
    private var displayedLocationName: String?
    private var isOneDrive: Bool { remoteProfile == nil && cloudProfile == nil }
    var locationPreferencePath: String {
        cloudProfile?.locationPath ?? remoteProfile?.locationPath ?? DesktopLocationPreferences.oneDriveOnlinePath
    }
    var locationTitle: String { displayedLocationName ?? cloudProfile?.name ?? remoteProfile?.name ?? "OneDrive online" }
    func updateLocationName(_ name: String?) {
        guard name != displayedLocationName else { return }
        displayedLocationName = name
        guard isViewLoaded else { return }
        title = folders.last?.name ?? locationTitle
        updateNavigation()
        rebuildTree()
    }
    private var scopedOnlineTrash: Bool { remoteProfile == nil }
    private var deleteTitle: String { L10n.get(remoteProfile == nil ? "move_to_trash" : "cloud_recovery_delete") }
    private func deleteSummary(_ selection: String) -> String {
        guard remoteProfile == nil else { return selection }
        let provider = cloudProfile?.providerDisplayName ?? "OneDrive"
        return selection + "\n\n" + L10n.get("cloud_provider_restore", provider)
    }
    private func onlineLocation(_ name: String? = nil) -> String {
        locationTitle + ":/" + (folders.map(\.name) + (name.map { [$0] } ?? [])).joined(separator: "/")
    }
    private func destinationLocation(_ parent: String?, name: String) async throws -> String {
        guard let client else { return locationTitle + ":/" + name }
        var components = [name], cursor = parent, seen = Set<String>()
        while let id = cursor {
            guard seen.insert(id).inserted, seen.count <= 100 else { throw OneDriveFailure.message("Invalid OneDrive folder hierarchy.") }
            let item = try await client.metadata(id)
            if item.root != nil { break }
            components.insert(item.name, at: 0)
            cursor = item.parentReference?.id
        }
        return locationTitle + ":/" + components.joined(separator: "/")
    }
    private func record(_ action: String, source: String, destination: String, undo: CloudUndoPayload? = nil, error: Error? = nil) {
        let keys = ["undo", "rename", "rename_button", "move_to_trash", "cloud_recovery_delete", "delete", "zip", "extract_archive", "duplicate", "remote_recovery", "folder", "copy", "move", "new_file"]
        let actionKey = keys.first { L10n.get($0) == action }
        var record = CloudOperationRecord(action: action, source: source, destination: destination, actionKey: actionKey)
        record.identifier = UUID().uuidString; record.undo = undo
        if let error {
            record.status = error is CancellationError ? "cancelled" : "failed"; record.failure = HistoryFailure(error)
            let key = (error as NSError).localizedDescription
            if L10n.strings.values.contains(where: { $0[key] != nil }) { record.failureKey = key }
            if case OneDriveFailure.temporarilyUnavailable(let status, _) = error {
                record.failureKey = status == 429 ? "cloud_rate_limited" : "cloud_temporarily_unavailable"
            } else if case OneDriveFailure.nameConflict = error {
                record.failureKey = "history_error_exists"
            } else if (error as NSError).domain == NSURLErrorDomain, (error as NSError).code == NSURLErrorTimedOut {
                record.failureKey = "cloud_timeout"
            }
        }
        commander?.operationHistory.append(.cloud(record: record))
    }
    private func finishCheckpoint(_ cleanup: () throws -> Void) throws {
#if targetEnvironment(macCatalyst)
        guard let commander else { throw OneDriveFailure.message(L10n.get("history_store_error")) }
        try commander.requireDurableOperationHistory()
#endif
        try cleanup()
    }
    private let filterField = CommanderFilterField()
    private let filterStatus = UILabel()
    private let clearFilterButton = UIButton(type: .system)
    private var visibleItems: [OneDriveItem] = []
    private var treeRows: [[OneDriveItem]] = [[]]
    private var treeChildren: [String: [OneDriveItem]] = [:]
    private var expanded: Set<String> = ["root"]
    private var backHistory: [[OneDriveItem]] = []
    private var forwardHistory: [[OneDriveItem]] = []
    private var selectedIDs = Set<String>()
    private var selectionAnchor: String?
    private var generation = UUID()
    static var clipboard: (selection: OneDriveSelection, move: Bool, revision: CommanderClipboardRevision)?
    private static let clipboardType = "com.opencommander.onedrive-selection"
    weak var commander: ViewController?
    private var previewURLs: [URL] = []
    private var retainedDragBytes: Int64 = 0
    private enum ExportOpening { case standard, chooseApplication }
    private var pendingExport: (file: URL, opening: ExportOpening?)?
    private var activeOperationPaths: (source: String, destination: String)?
    private func batch(_ selected: [OneDriveItem], action: String,
                       operation: (OneDriveItem) async throws -> Void) async throws {
        let failures = try await OnlineBatch.run(selected, operation: { item in
            self.activeOperationPaths = (self.onlineLocation(item.name), self.onlineLocation())
            try await operation(item)
        }, failed: { item, error in
            self.record(L10n.get(action), source: self.onlineLocation(item.name),
                destination: self.activeOperationPaths?.destination ?? self.onlineLocation(), error: error)
        })
        if failures > 0 {
            let notice = text("\(failures) Eintrag/Einträge fehlgeschlagen. Die übrigen Einträge wurden bearbeitet. Details stehen in der Historie.",
                              "\(failures) item(s) failed. The remaining items were processed. See History for details.")
            completionNotice = [completionNotice, notice].compactMap { $0 }.joined(separator: "\n")
        }
        // A listing refresh failure is not a failure of the last completed item.
        activeOperationPaths = (onlineLocation(), onlineLocation())
    }
    private var recoveryOffered = false
    private func offerUploadRecovery() {
        guard !recoveryOffered, authenticated, let client, presentedViewController == nil,
              view.window != nil, commander?.operationInProgress != true else { return }
        do {
            var allJobs: [PendingCloudUpload.Job] = []
            for job in try PendingCloudUpload.pending() where job.endpoint == client.clientID && commander?.ownsCloudCheckpoint(job.id) != true {
                if job.archiveExtraction != nil, try commander?.hasCloudHistoryCommit(job.id) == true {
                    // The archive output already has a durable History receipt.
                    // Its published object may since have been undone.
                    try PendingCloudUpload.finish(job)
                } else { allJobs.append(job) }
            }
            let publications = try CloudDownloadPublication.pending().filter { $0.download.endpoint == client.clientID && commander?.ownsCloudCheckpoint($0.id) != true }
            let downloads = try PendingCloudDownload.pending().filter { $0.endpoint == client.clientID && commander?.ownsCloudCheckpoint($0.id) != true }
            let allReplacements = try PendingCloudReplacement.pending().filter { $0.upload.endpoint == client.clientID && commander?.ownsCloudCheckpoint($0.id) != true }
            let moves = try PendingOnlineMove.pending().filter { $0.endpoint == client.clientID && commander?.ownsCloudCheckpoint($0.id) != true }
            let localMoves = try PendingLocalCloudMove.pending().filter { $0.uploaded.endpoint == client.clientID && commander?.ownsCloudCheckpoint($0.id) != true }
            let allCrossMoves = try PendingCrossCloudMove.pending().filter { $0.endpoint == client.clientID && commander?.ownsCloudCheckpoint($0.id) != true }
            let queuedUploads = allJobs.filter { CloudTransferCheckpoints.queueRecoveryEligible(.upload($0), client: PersistentOnlineUndo.client) }
            let queuedReplacements = allReplacements.filter { CloudTransferCheckpoints.queueRecoveryEligible(.replacement($0), client: PersistentOnlineUndo.client) }
            let queuedCrossMoves = allCrossMoves.filter { CloudTransferCheckpoints.queueRecoveryEligible(.crossMove($0), client: PersistentOnlineUndo.client) }
            let queuedUploadIDs = Set(queuedUploads.map(\.id)), queuedCrossIDs = Set(queuedCrossMoves.map(\.id))
            let queuedReplacementIDs = Set(queuedReplacements.map(\.id))
            let replacements = allReplacements.filter { !queuedReplacementIDs.contains($0.id) }
            let jobs = allJobs.filter { !queuedUploadIDs.contains($0.id) }
            let crossMoves = allCrossMoves.filter { !queuedCrossIDs.contains($0.id) }
            guard !jobs.isEmpty || !downloads.isEmpty || !replacements.isEmpty || !moves.isEmpty || !localMoves.isEmpty || !crossMoves.isEmpty || !publications.isEmpty || !queuedUploads.isEmpty || !queuedCrossMoves.isEmpty || !queuedReplacements.isEmpty else { return }
            recoveryOffered = true
            let count = jobs.count + downloads.count + replacements.count + moves.count + localMoves.count + crossMoves.count + publications.count + queuedUploads.count + queuedCrossMoves.count + queuedReplacements.count
            let alert = UIAlertController(title: text("Cloud-Übertragung fortsetzen", "Resume cloud transfer"),
                message: text("\(count) Übertragungen sind noch offen. Bestätigte Ersetzungen und Verschiebungen werden nach erneuter Prüfung fortgesetzt; Vorgängerversionen und verschobene Quellen bleiben wiederherstellbar. Andere Ziele werden nicht überschrieben.", "\(count) transfers remain. Confirmed replacements and moves resume after verification; previous versions and moved sources remain recoverable. Other destinations are not overwritten."), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: text("Später", "Later"), style: .cancel))
            alert.addAction(UIAlertAction(title: text("Fortsetzen", "Resume"), style: .default) { [weak self] _ in
                guard let self else { return }
                let onlyQueuedPublications = jobs.isEmpty && downloads.isEmpty && replacements.isEmpty && moves.isEmpty && localMoves.isEmpty && crossMoves.isEmpty
                self.run(transfer: true, historyAction: "copy", queueAdmission: onlyQueuedPublications) {
                    var failed = 0
                    for job in crossMoves {
                        try Task.checkCancellation()
                        self.activeOperationPaths = (job.sourceLocation, job.destinationLocation)
                        do {
                            let sourceClient = try PersistentOnlineUndo.client(job.sourceEndpoint)
                            self.observeTransfer(sourceClient)
                            defer { self.stopObservingTransfer(sourceClient) }
                            let undo = try await PendingCrossCloudMove.resume(job, source: sourceClient, target: client)
                            self.record(L10n.get(job.copyOnly == true ? "copy" : "move"), source: job.sourceLocation, destination: job.destinationLocation, undo: undo)
                            try self.finishCheckpoint { try PendingCrossCloudMove.finish(job) }
                        } catch is CancellationError { throw CancellationError() }
                        catch {
                            failed += 1
                            self.record(L10n.get(job.copyOnly == true ? "copy" : "move"), source: job.sourceLocation, destination: job.destinationLocation, error: error)
                        }
                    }
                    for job in jobs {
                        try Task.checkCancellation()
                        let action = L10n.get(job.moveIntent == nil ? (job.actionKey ?? "copy") : "move")
                        self.activeOperationPaths = (job.source, job.name)
                        do {
                            var parent = job.parent
                            if let id = parent { parent = try await client.restoreReference(id, path: job.parentPath).id }
                            let destination = try await self.destinationLocation(parent, name: job.name)
                            self.activeOperationPaths = (job.source, destination)
                            if let intent = job.moveIntent,
                               self.commander?.allowTransferPaths(writing: [URL(fileURLWithPath: intent.original)]) == false { throw CancellationError() }
                            let undo: CloudUndoPayload?
                            if job.moveIntent == nil { undo = try await PendingCloudUpload.resume(job, client: client) }
                            else { undo = try await PendingCloudUpload.resumeMove(job, client: client) }
                            if let record = job.archiveRecord(undo: undo) {
                                guard let commander = self.commander else { throw CancellationError() }
                                try commander.acceptCloudTransferHistory(job.id, operations: [.cloud(record: record)])
                            } else { self.record(action, source: job.source, destination: destination, undo: undo) }
                            try self.finishCheckpoint { try PendingCloudUpload.finish(job) }
                        } catch is CancellationError { throw CancellationError() }
                        catch {
                            failed += 1
#if DEBUG && targetEnvironment(macCatalyst)
                            if CommanderRuntimeHooks.isMacUITestHost, let root = AppDelegate.macUITestRoot {
                                // Only our own message enum, never URLSession userInfo
                                // (which may contain a preauthenticated capability URL).
                                let diagnostic: String
                                if case OneDriveFailure.message(let message) = error { diagnostic = message }
                                else if case OneDriveFailure.temporarilyUnavailable(let status, let delay) = error { diagnostic = "HTTP \(status); retry-after \(delay)" }
                                else { diagnostic = "\((error as NSError).domain):\((error as NSError).code)" }
                                try? Data(diagnostic.utf8).write(to: root.appendingPathComponent("CloudRecoveryFailure.txt"), options: .atomic)
                            }
#endif
                            self.record(action, source: job.source,
                                destination: self.activeOperationPaths?.destination ?? job.name, error: error)
                        }
                    }
                    for job in replacements {
                        try Task.checkCancellation()
                        self.activeOperationPaths = (job.upload.source, job.upload.name)
                        do {
                            if let intent = job.moveIntent {
                                let undo = try await PendingCloudReplacement.resumeMove(job, client: client)
                                self.record(L10n.get("move"), source: intent.original, destination: intent.destination, undo: undo)
                                try self.finishCheckpoint { try PendingCloudReplacement.finish(job) }
                                continue
                            }
                            let result = try await PendingCloudReplacement.resume(job, client: client)
                            let destination = try await self.destinationLocation(result.parent, name: result.name)
                            self.record(L10n.get("copy"), source: job.upload.source, destination: destination,
                                undo: try PersistentOnlineUndo.replacement(client, record: result, account: job.upload.account))
                            try self.finishCheckpoint { try PendingCloudReplacement.finish(job) }
                        } catch is CancellationError { throw CancellationError() }
                        catch {
                            failed += 1
                            self.record(L10n.get(job.moveIntent == nil ? "copy" : "move"), source: job.upload.source, destination: job.upload.name, error: error)
                        }
                    }
                    for job in localMoves {
                        try Task.checkCancellation()
                        self.activeOperationPaths = (job.original, job.destinationLocation)
                        do {
                            let undo = try await PendingLocalCloudMove.resume(job, client: client)
                            self.record(L10n.get("move"), source: job.original, destination: job.destinationLocation, undo: undo)
                            try self.finishCheckpoint { try PendingLocalCloudMove.finish(job) }
                        } catch is CancellationError { throw CancellationError() }
                        catch {
                            failed += 1
                            self.record(L10n.get("move"), source: job.original, destination: job.destinationLocation, error: error)
                        }
                    }
                    for job in moves {
                        try Task.checkCancellation()
                        self.activeOperationPaths = (job.sourceLocation, job.destinationLocation)
                        do {
                            let undo = try await PendingOnlineMove.resume(job, client: client)
                            self.record(L10n.get("move"), source: job.sourceLocation, destination: job.destinationLocation, undo: undo)
                            try self.finishCheckpoint { try PendingOnlineMove.finish(job) }
                        } catch is CancellationError { throw CancellationError() }
                        catch {
                            failed += 1
                            self.record(L10n.get("move"), source: job.sourceLocation, destination: job.destinationLocation, error: error)
                        }
                    }
                    for job in downloads {
                        try Task.checkCancellation()
                        self.activeOperationPaths = (job.name, job.directory)
                        do {
                            guard try await client.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_account") }
                            if job.move == true, PendingCloudDownload.hasMovePublication(job) {
                                guard self.commander?.allowTransferPaths(writing: [try PendingCloudDownload.destination(job)]) != false else { throw CancellationError() }
                                let undo = try await PendingCloudDownload.completeMove(job, client: client, sourceLocation: self.onlineLocation(job.name))
                                self.record(L10n.get("move"), source: self.onlineLocation(job.name), destination: job.directory, undo: undo)
                                try self.finishCheckpoint { try PendingCloudDownload.finish(job) }
                                continue
                            }
                            let item = try await client.restoreReference(job.itemID, path: job.itemPath)
                            let selection = OneDriveSelection(browser: self, items: [item], generation: self.generation)
                            selection.parentID = item.parentReference?.id
                            try await self.exportOnlineItems(selection, to: PendingCloudDownload.destination(job), move: job.move == true)
                        } catch is CancellationError { throw CancellationError() }
                        catch {
                            failed += 1
                            self.record(L10n.get(job.move == true ? "move" : "copy"), source: job.name, destination: job.directory, error: error)
                        }
                    }
                    // Recovered flat uploads/moves go through the same fresh
                    // authority and lifetime owner as a newly prepared intent.
                    let queuedRecovery = queuedUploads.map { (CloudTransferCheckpoints.Checkpoint.upload($0), $0.source, $0.name, $0.moveIntent == nil ? ($0.actionKey ?? "copy") : "move") } +
                        queuedReplacements.map { (CloudTransferCheckpoints.Checkpoint.replacement($0), $0.upload.source, $0.upload.name, $0.moveIntent == nil ? "copy" : "move") } +
                        queuedCrossMoves.map { (CloudTransferCheckpoints.Checkpoint.crossMove($0), $0.sourceLocation, $0.destinationLocation, $0.copyOnly == true ? "copy" : "move") }
                    for (checkpoint, source, destination, action) in queuedRecovery {
                        try Task.checkCancellation()
                        self.activeOperationPaths = (source, destination)
                        do {
                            guard let commander = self.commander else { throw CancellationError() }
                            try await commander.admitCloudCheckpoint(checkpoint, recovering: true)
                        } catch is CancellationError { throw CancellationError() }
                        catch {
                            failed += 1
                            self.record(L10n.get(action), source: source, destination: destination, error: error)
                        }
                    }
                    // Admit durable outer publications last: no unclaimed
                    // legacy mutation may start underneath their queue workers.
                    for job in publications {
                        try Task.checkCancellation()
                        self.activeOperationPaths = (job.source, job.target.path)
                        do {
                            guard let commander = self.commander else { throw CancellationError() }
                            try await commander.admitCloudCheckpoint(.download(job), recovering: true)
                        } catch is CancellationError { throw CancellationError() }
                        catch {
                            failed += 1
                            self.record(L10n.get(job.download.move == true ? "move" : "copy"), source: job.source, destination: job.target.path, error: error)
                        }
                    }
                    if failed > 0 {
                        self.completionNotice = self.text("\(failed) Übertragung(en) konnten nicht fortgesetzt werden. Details stehen in der Historie; die Zwischenstände bleiben erhalten. Aktualisieren bietet einen erneuten Versuch an.",
                            "\(failed) transfer(s) could not resume. See History for details; checkpoints are retained. Refresh to retry.")
                    }
                    try await self.load()
                }
            })
            present(alert, animated: true)
        } catch { self.error(HistoryFailure.presentation(error)) }
    }
    private enum ConflictChoice { case keepBoth, replace, skip, cancel }
    private struct DestinationPlan { let name: String; var replacing: OneDriveItem? = nil }
    private var conflictPrompt: (UIViewController, CheckedContinuation<ConflictChoice, Never>)?
    private func availableOperationPresenter() async throws -> UIViewController {
        let deadline = ProcessInfo.processInfo.systemUptime + 30
#if DEBUG
        var notedWait = false
#endif
        while true {
            try Task.checkCancellation()
            let host: UIViewController? = commander?.ownsForegroundOperation(self) == true ? commander : self
            guard let host, host.viewIfLoaded?.window != nil else { throw CancellationError() }
            if host.presentedViewController == nil, commander?.presentedViewController == nil,
               !host.isBeingDismissed, !host.isBeingPresented {
#if DEBUG
                tracePreview("presentation ready root=\(host === commander)")
#endif
                return host
            }
#if DEBUG
            if !notedWait { tracePreview("presentation waiting"); notedWait = true }
#endif
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw CloudConnection.failure("operation_dialog_busy") }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }
    private func presentOperationPicker(_ picker: OnlineOperationDocumentPicker) async throws {
        let host = try await availableOperationPresenter()
        picker.operationOwner = host === self ? nil : self
        host.present(picker, animated: true)
    }
    private func exportDownloadedFile(_ url: URL, opening: ExportOpening? = nil) async throws {
        cleanExport()
        pendingExport = (url, opening)
        let picker = OnlineOperationDocumentPicker(forExporting: [url], asCopy: true)
        picker.delegate = self
        do { try await presentOperationPicker(picker) }
        catch { cleanExport(); throw error }
    }
    private func finishConflict(_ choice: ConflictChoice) {
        guard let (alert, continuation) = conflictPrompt else { return }
        conflictPrompt = nil
        if alert.presentingViewController != nil {
            alert.dismiss(animated: false) { continuation.resume(returning: choice) }
        } else { continuation.resume(returning: choice) }
    }
    private func conflictChoice(name: String, alternative: String, canReplace: Bool) async throws -> ConflictChoice {
        let presenter = try await availableOperationPresenter()
        let choice: ConflictChoice = await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, presenter.viewIfLoaded?.window != nil else { continuation.resume(returning: .cancel); return }
                let explanation = canReplace
                    ? self.text("Ersetzen bewahrt die Vorgängerversion zur Wiederherstellung; Ordner werden vollständig ersetzt, nicht zusammengeführt.", "Replace retains the previous version for recovery; folders are replaced completely, not merged.")
                    : self.text("Bei diesem Verschiebevorgang ist Ersetzen noch nicht verfügbar. Beide behalten verändert das vorhandene Ziel nicht.", "Replace is not yet available for this move. Keep Both leaves the existing destination unchanged.")
                var actions: [OnlineConflictAction] = []
                if canReplace { actions.append(.init(title: L10n.get("replace"), identifier: "OnlineConflictReplace", destructive: true, choose: { [weak self] in self?.finishConflict(.replace) })) }
                actions.append(.init(title: self.text("Beide behalten", "Keep Both"), identifier: "OnlineConflictKeepBoth", choose: { [weak self] in self?.finishConflict(.keepBoth) }))
                actions.append(.init(title: self.text("Überspringen", "Skip"), identifier: "OnlineConflictSkip", choose: { [weak self] in self?.finishConflict(.skip) }))
                actions.append(.init(title: L10n.get("cancel"), identifier: "OnlineConflictCancel", choose: { [weak self] in self?.finishConflict(.cancel) }))
                let alert = OnlineConflictController(title: self.text("Name bereits vorhanden", "Name already exists"),
                    message: self.text("‚\(name)‘ ist im Zielordner bereits vorhanden. Beide behalten erstellt ‚\(alternative)‘. ",
                        "‘\(name)’ already exists in the destination. Keep Both creates ‘\(alternative)’. ") + explanation,
                    choices: actions, cancel: { [weak self] in self?.finishConflict(.cancel) })
                self.conflictPrompt = (alert, continuation)
                presenter.present(alert, animated: true)
#if DEBUG
                self.tracePreview("conflict presentation requested")
#endif
            }
        }, onCancel: { [weak self] in Task { @MainActor in self?.finishConflict(.cancel) } })
        try Task.checkCancellation()
        if case .cancel = choice { throw CancellationError() }
        return choice
    }
    private func destinationPlan(_ name: String, folder: Bool, parent: String?, excluding: String? = nil,
                                 allowReplacement: Bool) async throws -> DestinationPlan? {
        guard let client else { throw CancellationError() }
        let listing = try await client.children(of: parent).filter { $0.id != excluding }
        let alternative = OneDriveConflictNames.available(name, folder: folder, existing: listing.map(\.name))
        guard alternative != name else { return DestinationPlan(name: name) }
        let existing = listing.first { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(name) }
        switch try await conflictChoice(name: name, alternative: alternative, canReplace: allowReplacement && existing != nil) {
        case .keepBoth: return DestinationPlan(name: alternative)
        case .replace: guard let existing else { throw RemoteConnection.failure("remote_changed") }; return DestinationPlan(name: existing.name, replacing: existing)
        case .skip: return nil
        case .cancel: throw CancellationError()
        }
    }
    func undoOnlineOperation() {
        guard let client, !busy else {
            commander?.updateGlobalStatus(L10n.get("undo_empty")); return
        }
        commander?.undoLatestCloudOperation(endpoint: client.clientID)
    }
    private var sortField = 0
    private var ascending = true
    private let backButton = UIButton(type: .system)
    private let forwardButton = UIButton(type: .system)
    private var forwardArchive: OneDriveItem?
    private let upButton = UIButton(type: .system)
    private let actionButton = UIButton(type: .system)
    private var palette: ViewController.ThemeColors { ViewController.ThemeColors(darkMode: traitCollection.userInterfaceStyle == .dark) }
    private func key(_ path: [OneDriveItem]) -> String { path.last?.id ?? "root" }
    var hasSelection: Bool { !selectedIDs.isEmpty && !busy }
    var hasSelectedArchives: Bool { selectedItems.contains { !$0.isFolder && CommanderNativeArchive.supports($0.name) } }
    var currentParentID: String? { folders.last?.id }
    var connectionIdentifier: String? { client?.clientID }
    private var selectedItems: [OneDriveItem] { visibleItems.filter { selectedIDs.contains($0.id) } }
    var selection: OneDriveSelection { OneDriveSelection(browser: self, items: selectedItems, generation: generation) }
    var duplicateSearchSource: DuplicateSearchController.Online? {
        guard remoteProfile == nil, authenticated, !busy, let client else { return nil }
        return .init(title: locationTitle, profile: cloudProfile, folders: folders, client: client)
    }

    func commanderTool(_ mode: CommanderToolsController.Mode, left: OneDriveBrowser?, right: OneDriveBrowser?, leftURL: URL, rightURL: URL) -> CommanderToolsController? {
        guard !busy, left?.busy != true, right?.busy != true, let client, mode != .rename || !selectedItems.isEmpty else { return nil }
        let initialFolders = folders, selected = selectedItems
        let base = remoteProfile?.root ?? "/"
        let path = (base == "/" ? "" : base) + "/" + folders.map(\.name).joined(separator: "/")
        let hidden = UserDefaults.commander.bool(forKey: "show_hidden_files")
        let controller = CommanderToolsController(mode: mode, root: URL(fileURLWithPath: path), other: rightURL, selected: [], hidden: hidden)
        controller.displayRoot = mode == .compare ? (left?.onlineLocation() ?? leftURL.path) : onlineLocation()
        controller.displayOther = right?.onlineLocation() ?? rightURL.path
        var renamePlan: [CommanderOnlineTools.Rename] = []
        var results: [String: CommanderOnlineTools.Entry] = [:]
        controller.onlineRun = { [weak self, weak controller] query, matchCase, searchPath, fields in
            guard let self else { throw CancellationError() }
            self.busy = true; self.updateNavigation()
            defer { self.busy = false; self.updateNavigation() }
            switch mode {
            case .search:
                guard base == "/" || searchPath == base || searchPath.hasPrefix(base + "/") else { throw RemoteConnection.failure("remote_invalid") }
                let relative = base == "/" ? searchPath : String(searchPath.dropFirst(base.count))
                let parents = try await CommanderOnlineTools.resolve(relative.isEmpty ? "/" : relative, client: client)
                let entries = try await CommanderOnlineTools.scan(client, ancestors: parents, hidden: hidden) { count in
                    controller?.report("\(count) " + self.text("Einträge geprüft …", "entries checked …"))
                }
                results = [:]
                return try entries.filter { try CommanderOnlineTools.matches($0.item.name, query: query, caseSensitive: matchCase) }.map { entry in
                    let url = URL(string: "opencommander-online://result/" + UUID().uuidString)!
                    results[url.absoluteString] = entry
                    let fullPath = (base == "/" ? "" : base) + "/" + (entry.ancestors.map(\.name) + [entry.item.name]).joined(separator: "/")
                    return .init(title: entry.item.name, detail: self.locationTitle + ":" + fullPath, url: url)
                }
            case .compare:
                @MainActor func content(_ browser: OneDriveBrowser?, _ local: URL) async throws -> [String: String] {
                    if let browser, let service = browser.client {
                        return try await CommanderOnlineTools.content(service, ancestors: browser.folders, hidden: hidden) { done, total in
                            controller?.report(browser.locationTitle + ": \(done)/\(total)")
                        }
                    }
                    var snapshot = try await RemoteContent.snapshotAsync(local, hidden: hidden); snapshot.removeValue(forKey: "")
                    return snapshot
                }
                let a = try await content(left, leftURL), b = try await content(right, rightURL)
                try Task.checkCancellation()
                return Set(a.keys).union(b.keys).sorted().compactMap { path in
                    if a[path] == "directory" && b[path] == "directory" { return nil }
                    let label = a[path] == nil ? self.text("Nur rechts", "Right only") : b[path] == nil ? self.text("Nur links", "Left only") : a[path] == b[path] ? self.text("Gleich", "Equal") : self.text("Unterschiedlich", "Different")
                    return .init(title: label + " · " + path, detail: "", url: nil)
                }
            case .rename:
                renamePlan = try await CommanderOnlineTools.renamePlan(client, parent: initialFolders.last?.id, selected: selected, fields: fields)
                return renamePlan.map { .init(title: $0.item.name + " → " + $0.name, detail: self.onlineLocation(), url: nil) }
            }
        }
        if mode == .rename {
            controller.onlineApply = { [weak self] in
                guard let self else { throw CancellationError() }
                let plan = renamePlan; renamePlan = []
                self.busy = true; self.updateNavigation()
                defer {
                    self.busy = false; self.treeChildren = [:]; self.updateNavigation()
                    Task { try? await self.load() }
                }
                let account = try await client.accountIdentity()
                var proofs: [String: [String: String]] = [:], parentPaths: [String: String] = [:]
                for row in plan {
                    proofs[row.item.id] = try await CommanderOnlineTools.contentSnapshot(client, item: row.item)
                    parentPaths[row.item.id] = try client.persistentPath(row.item.parentReference?.id)
                }
                return try await CommanderOnlineTools.rename(client, plan: plan) { row in
                    do {
                        guard try await client.accountIdentity() == account else { throw CloudConnection.failure("cloud_undo_account") }
                        let renamed = try await client.metadata(row.item.id)
                        let undo = try PersistentOnlineUndo.relocation(client, current: renamed, content: proofs[row.item.id] ?? [:], parent: row.item.parentReference?.id,
                            parentPath: parentPaths[row.item.id], name: row.item.name, account: account)
                        self.record(L10n.get("rename"), source: self.onlineLocation(row.item.name), destination: self.onlineLocation(row.name), undo: undo)
                    } catch {
                        self.record(L10n.get("rename"), source: self.onlineLocation(row.item.name), destination: self.onlineLocation(row.name))
                        self.record(L10n.get("remote_recovery"), source: self.onlineLocation(row.item.name), destination: self.onlineLocation(row.name), error: error)
                    }
                }
            }
        }
        controller.onOpen = { [weak self] url in
            guard let self, let entry = results[url.absoluteString] else { return }
            self.navigate(entry.item.isFolder ? entry.ancestors + [entry.item] : entry.ancestors)
        }
        return controller
    }
    func selectAllOnline() { selectedIDs = Set(visibleItems.map(\.id)); tableView.reloadData(); updateNavigation(); onStateChanged?() }
    func clearOnlineSelection() {
        selectionAnchor = nil
        guard !selectedIDs.isEmpty else { return }
        selectedIDs.removeAll()
        updateFileSelectionAppearance()
        updateNavigation()
        onStateChanged?()
    }
    func renameOnlineSelection() { if let item = selectedItems.first, selectedItems.count == 1, !busy { namePrompt(item: item) } }
    func deleteOnlineSelection() {
        let selected = selectedItems
        guard !selected.isEmpty, !busy else { return }
        let deleteTitle = self.deleteTitle
        let summary = FileConfirmationSummary.message(for: selected, name: \.name)
        let alert = UIAlertController(title: deleteTitle, message: deleteSummary(summary), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: deleteTitle, style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.run(transfer: true, historyAction: "delete", scopedMutation: self.scopedOnlineTrash) { [weak self] in
                guard let self, let client = self.client else { return }
                try await self.batch(selected, action: "delete") { item in
                    try Task.checkCancellation()
                    try await self.deleteAndRecord(client, item: item)
                }
                try await self.load()
            }
        })
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        present(alert, animated: true)
    }
    func previewOnlineSelection(open: Bool = false) { if let item = selectedItems.first { openOnline(item, intent: open ? .open : .preview) } }
    func zipOnlineSelection() {
        let selected = selectedItems, parent = folders.last?.id
        guard !selected.isEmpty, !busy else { return }
        run(transfer: true, historyAction: "zip") { [weak self] in
            guard let self, let client = self.client else { return }
            let account = try await client.accountIdentity()
            let staging = FileManager.default.temporaryDirectory.appendingPathComponent("OpenCommanderOnlineZIP-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: staging) }
            var sources: [URL] = []
            for item in selected {
                self.activeOperationPaths = (self.onlineLocation(item.name), self.onlineLocation())
                let downloaded = try await client.downloadTree(item)
                defer { try? FileManager.default.removeItem(at: downloaded.deletingLastPathComponent()) }
                let source = staging.appendingPathComponent(item.name)
                try FileManager.default.copyItem(at: downloaded, to: source)
                sources.append(source)
            }
            let existing = Set(try await client.children(of: parent).map { $0.name.lowercased() })
            let stem = selected.count == 1 ? (selected[0].isFolder ? selected[0].name : (selected[0].name as NSString).deletingPathExtension) : "Archive"
            var name = stem + ".zip", index = 2
            while existing.contains(name.lowercased()) || sources.contains(where: { $0.lastPathComponent.lowercased() == name.lowercased() }) {
                name = stem + " \(index).zip"; index += 1
            }
            let destination = staging.appendingPathComponent(name)
            self.activeOperationPaths = (selected.map { self.onlineLocation($0.name) }.joined(separator: ", "), self.onlineLocation(name))
            let worker = Task.detached(priority: .userInitiated) {
                try Self.createOnlineArchive(sources: sources, destination: destination)
            }
            try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            try Task.checkCancellation()
            let job = try await PendingCloudUpload.prepare(destination, source: selected.map { self.onlineLocation($0.name) }.joined(separator: ", "),
                client: client, parent: parent, account: account, actionKey: "zip")
            let undo = try await PendingCloudUpload.resume(job, client: client)
            self.record(L10n.get("zip"), source: selected.map { self.onlineLocation($0.name) }.joined(separator: ", "), destination: self.onlineLocation(name), undo: undo)
            try self.finishCheckpoint { try PendingCloudUpload.finish(job) }
            try await self.load()
        }
    }
    enum ArchiveDestination {
        case fileSystem(URL, FileDropDestination)
        case online(OneDriveBrowser, any CommanderOnlineClient, parent: String?, generation: UUID, location: String)
    }

    func archiveDestination() -> ArchiveDestination? {
        guard !busy, authenticated, let client else { return nil }
        return .online(self, client, parent: folders.last?.id, generation: generation, location: onlineLocation())
    }

    func extractOnlineSelection(to destination: ArchiveDestination) {
        let selected = selectedItems.filter { !$0.isFolder && CommanderNativeArchive.supports($0.name) }
        guard !selected.isEmpty, !busy, let sourceClient = client else { return }
        var reservation = CommanderLocalReservation(reading: cloudProfile.map { [URL(fileURLWithPath: $0.configPath)] } ?? [])
        if case .fileSystem(let directory, _) = destination {
            guard commander?.allowTransferPaths(writing: [directory]) != false else { return }
            reservation = reservation.including(writing: [directory])
        }
        run(transfer: true, historyAction: "extract_archive", independentDeletionReservation: reservation) { [weak self] in
            guard let self else { return }
            let account = try await self.archiveDestinationAccount(destination)
            let extract: (OneDriveItem) async throws -> Void = { item in
                let location = self.onlineLocation(item.name)
                self.activeOperationPaths = (location, self.archiveDestinationPath(destination))
                let downloaded = try await sourceClient.downloadListedVersion(item)
                defer { try? FileManager.default.removeItem(at: downloaded.deletingLastPathComponent()) }
                try await self.extractAndPublish(downloaded, prefixes: [], sourceLocation: location,
                                                 to: destination, account: account)
            }
            if selected.count == 1, let item = selected.first {
                try await extract(item)
            } else {
                try await self.batch(selected, action: "extract_archive", operation: extract)
            }
            try await self.refreshArchiveDestination(destination)
        }
    }

    func extractLocalArchive(_ entry: FileEntry, prefixes: [String], to destination: ArchiveDestination) {
        let archive = entry.url
        guard !busy, commander?.allowTransferPaths(reading: [archive]) != false else { return }
        let archiveUse: OnlineArchiveSnapshot.Use?
        do { archiveUse = try entry.onlineArchive?.retainUse() }
        catch { return }
        let reservation = CommanderLocalReservation(reading: [archive])
        run(transfer: true, historyAction: "extract_archive", independentDeletionReservation: reservation) { [weak self] in
            guard let self else { return }
            defer { withExtendedLifetime(archiveUse) {} }
            let sourceLocation = entry.onlineArchive?.location ?? archive.path
            self.activeOperationPaths = (sourceLocation, self.archiveDestinationPath(destination))
            let account = try await self.archiveDestinationAccount(destination)
            let accessed = archive.startAccessingSecurityScopedResource()
            defer { if accessed { archive.stopAccessingSecurityScopedResource() } }
            try await self.extractAndPublish(archive, prefixes: prefixes, sourceLocation: sourceLocation,
                                              to: destination, account: account)
            try await self.refreshArchiveDestination(destination)
        }
    }

    private func archiveDestinationPath(_ destination: ArchiveDestination) -> String {
        switch destination {
        case .fileSystem(let directory, _): return directory.path
        case .online(_, _, _, _, let location): return location
        }
    }

    private func archiveDestinationAccount(_ destination: ArchiveDestination) async throws -> String? {
        guard case .online(_, let client, _, _, _) = destination else { return nil }
        return try await client.accountIdentity()
    }

    private func refreshArchiveDestination(_ destination: ArchiveDestination) async throws {
        activeOperationPaths = nil
        if case .online(let browser, let client, let parent, let generation, _) = destination,
           browser.client === client, browser.generation == generation, browser.folders.last?.id == parent {
            try await browser.load()
        }
    }

    private func extractAndPublish(_ archive: URL, prefixes: [String], sourceLocation: String,
                                   to destination: ArchiveDestination, account: String?) async throws {
        guard let commander else { throw CancellationError() }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("OpenCommanderExtract-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let contents = root.appendingPathComponent("contents", isDirectory: true)
        let worker = Task.detached(priority: .userInitiated) {
            do {
                try HostFileSystem.coordinatedRead(at: archive) { readable in
                    try CommanderNativeArchive.extract(readable, prefixes: prefixes, to: contents,
                                                       checkCancellation: { try Task.checkCancellation() })
                }
            } catch let error as CocoaError where error.code == .fileReadCorruptFile || error.code == .fileReadTooLarge {
                throw CommanderArchiveFailure.unreadable
            }
            return try FileManager.default.contentsOfDirectory(at: contents, includingPropertiesForKeys: [.isDirectoryKey])
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
        let entries = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
        try commander.requireDurableOperationHistory()

        switch destination {
        case .fileSystem(let directory, let binding):
            let accessed = directory.startAccessingSecurityScopedResource()
            defer { if accessed { directory.stopAccessingSecurityScopedResource() } }
            var records: [FileUndoRecord] = []
            defer {
                if !records.isEmpty { commander.operationHistory.append(.copy(files: records)) }
            }
            for child in entries {
                try Task.checkCancellation()
                guard binding.isCurrent else { throw CommanderArchiveFailure.destinationChanged }
                let target = commander.uniqueURL(in: directory, name: child.lastPathComponent)
                activeOperationPaths = (sourceLocation, target.path)
                let publication = Task.detached(priority: .userInitiated) {
                    let content = try SafeFileOperations.snapshot(child, contentOnly: true, checkCancellation: { try Task.checkCancellation() })
                    _ = try SafeFileOperations.copyReplacing(source: child, destination: target, replace: false, copy: { source, payload in
                        guard binding.isCurrent else { throw CommanderArchiveFailure.destinationChanged }
                        try FileManager.default.copyItem(at: source, to: payload)
                        guard try SafeFileOperations.snapshot(payload, rootName: source.lastPathComponent, contentOnly: true,
                                                              checkCancellation: { try Task.checkCancellation() }) == content else {
                            throw SafeFileOperations.conflict(target)
                        }
                    }, publish: { payload, destination in
                        try Task.checkCancellation()
                        guard binding.isCurrent else { throw CommanderArchiveFailure.destinationChanged }
                        try FileManager.default.moveItem(at: payload, to: destination)
                    })
                    let record = FileUndoRecord(source: archive, destination: target, replacedBackup: nil)
                    record.displaySource = sourceLocation
                    return record
                }
                records.append(try await withTaskCancellationHandler(operation: { try await publication.value },
                                                                      onCancel: { publication.cancel() }))
            }
        case .online(let browser, let client, let parent, let generation, let location):
            guard let account else { throw CloudConnection.failure("cloud_config_changed") }
            let group = UUID()
            var names = try await client.children(of: parent).map(\.name)
            for child in entries {
                try Task.checkCancellation()
                guard browser.client === client, browser.generation == generation, browser.folders.last?.id == parent,
                      try await client.accountIdentity() == account else { throw CloudConnection.failure("cloud_config_changed") }
                let folder = try child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
                let name = OneDriveConflictNames.available(child.lastPathComponent, folder: folder, existing: names)
                names.append(name)
                let publication = root.appendingPathComponent("upload-\(UUID().uuidString)", isDirectory: true)
                try fm.createDirectory(at: publication, withIntermediateDirectories: false)
                let payload = publication.appendingPathComponent(name, isDirectory: folder)
                try fm.moveItem(at: child, to: payload)
                let target = location + (location.hasSuffix("/") ? "" : "/") + name
                activeOperationPaths = (sourceLocation, target)
                let job = try await PendingCloudUpload.prepare(payload, source: sourceLocation, client: client,
                    parent: parent, account: account, actionKey: "extract_archive",
                    nativeTreePublication: folder && client is OneDriveClient,
                    providerTreePublication: folder && CommanderProviderSourceIdentity.supported(client) != nil,
                    archiveExtraction: .init(group: group, destination: target))
                let undo = try await PendingCloudUpload.resume(job, client: client)
                guard let record = job.archiveRecord(undo: undo) else { throw CloudConnection.failure("cloud_undo_changed") }
                try commander.acceptCloudTransferHistory(job.id, operations: [.cloud(record: record)])
                try finishCheckpoint { try PendingCloudUpload.finish(job) }
            }
        }
    }

    nonisolated private static func createOnlineArchive(sources: [URL], destination: URL) throws {
        var pending = sources.map { (path: $0.lastPathComponent, url: $0) }
        var entries: [(path: String, url: URL)] = []
        var limits = SafeArchiveLimits()
        while let entry = pending.popLast() {
            try Task.checkCancellation()
            let values = try entry.url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
            try limits.include(path: entry.path, size: UInt64(max(0, values.isDirectory == true ? 0 : (values.fileSize ?? 0))), symbolicLink: values.isSymbolicLink == true)
            entries.append(entry)
            if values.isDirectory == true {
                for child in try FileManager.default.contentsOfDirectory(at: entry.url, includingPropertiesForKeys: nil) {
                    pending.append((entry.path + "/" + child.lastPathComponent, child))
                }
            }
        }
        let archive = try Archive(url: destination, accessMode: .create, pathEncoding: nil)
        for entry in entries {
            try Task.checkCancellation()
            try archive.addEntry(with: entry.path, fileURL: entry.url, compressionMethod: .deflate)
        }
    }
    func infoOnlineSelection() {
        guard let selected = selectedItems.first else { return }
        showOnlineInfo(selected)
    }
    private func showOnlineInfo(_ selected: OneDriveItem, expectedLocation: String? = nil) {
        guard let client else { return }
        let expectedGeneration = generation
        let location = onlineLocation(selected.name)
        guard expectedLocation == nil || expectedLocation == location else { return }
        run(readOnly: true) { [weak self] in
            guard let self else { return }
            let item = try await client.metadata(selected.id)
            guard selected.matchesPropertiesEntry(item) else { throw RemoteConnection.failure("remote_changed") }
            let unknown = L10n.get("properties_unknown")
            let reportedSize = item.size.flatMap { $0 >= 0 ? CommanderFileProperties.byteDescription($0) : nil }
            let size = item.isFolder ? L10n.get("properties_folder_uncalculated") : reportedSize ?? unknown
            var kind = L10n.get(item.isFolder ? "folder" : "file")
            if !item.isFolder, let mimeType = item.file?.mimeType, !mimeType.isEmpty,
               mimeType.utf8.count <= 255, mimeType.utf8.allSatisfy({ (33...126).contains($0) }) {
                kind += " — " + mimeType
            }
            func details(size: String, item: OneDriveItem) -> String {
                String(format: L10n.get("file_info_message"), item.name, kind, location, size,
                    CommanderFileProperties.onlineModifiedDescription(item.createdDateTime),
                    CommanderFileProperties.onlineModifiedDescription(item.lastModifiedDateTime), unknown)
                    + "\n\n" + CommanderFileProperties.supplementalDescription()
            }
            @MainActor func checkContext(_ owner: OneDriveBrowser?) throws {
                try Task.checkCancellation()
                guard let owner, owner.generation == expectedGeneration, owner.client === client,
                      owner.onlineLocation(item.name) == location, owner.viewIfLoaded?.window != nil else {
                    throw RemoteConnection.failure("remote_changed")
                }
            }
            let message = details(size: size, item: item)
            try Task.checkCancellation()
            guard self.generation == expectedGeneration, self.client === client,
                  self.onlineLocation(item.name) == location, self.viewIfLoaded?.window != nil else { return }
            self.commander?.showScrollableDialog(title: L10n.get("file_info"), message: message,
                actionTitle: item.canCalculateFolderSize ? L10n.get("calculate_folder_size") : nil,
                update: { [weak self] completion in
                    let task = Task { @MainActor [weak self] in
                        do {
                            let result = try await CommanderOnlineTools.verifiedFolderSize(client, selected: item) {
                                try checkContext(self)
                            }
                            completion(details(size: result.report.summary, item: result.item))
                        } catch {
                            guard !Task.isCancelled else { return }
                            if let accountAction = HistoryFailure(error).accountAction {
                                NotificationCenter.default.post(name: OneDriveClient.listingChanged, object: client.clientID,
                                    userInfo: ["accessError": error, "bindingChanged": accountAction == .rebind])
                            }
                            completion(message + "\n\n" + HistoryFailure.presentation(error))
                        }
                    }
                    return { task.cancel() }
                })
        }
    }
    func duplicateOnlineSelection() {
        let selected = selectedItems, parent = folders.last?.id
        guard !selected.isEmpty else { return }
        run(transfer: true, historyAction: "duplicate") { [weak self] in
            guard let self, let client = self.client else { return }
            let account = try await client.accountIdentity()
            var names = Set(try await client.children(of: parent).map { $0.name.lowercased() })
            try await self.batch(selected, action: "duplicate") { item in
                let url = try await client.downloadTree(item)
                defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                let suffix = item.isFolder ? "" : (item.name as NSString).pathExtension
                let stem = suffix.isEmpty ? item.name : (item.name as NSString).deletingPathExtension
                var name = "", index = 1
                repeat {
                    name = stem + self.text(" Kopie", " copy") + (index == 1 ? "" : " \(index)") + (suffix.isEmpty ? "" : "." + suffix)
                    index += 1
                } while names.contains(name.lowercased())
                names.insert(name.lowercased())
                self.activeOperationPaths = (self.onlineLocation(item.name), self.onlineLocation(name))
                let renamed = url.deletingLastPathComponent().appendingPathComponent(name)
                try FileManager.default.moveItem(at: url, to: renamed)
                let job = try await PendingCloudUpload.prepare(renamed, source: self.onlineLocation(item.name),
                    client: client, parent: parent, account: account, actionKey: "duplicate")
                let undo = try await PendingCloudUpload.resume(job, client: client)
                self.record(L10n.get("duplicate"), source: self.onlineLocation(item.name), destination: self.onlineLocation(name), undo: undo)
                try self.finishCheckpoint { try PendingCloudUpload.finish(job) }
            }
            try await self.load()
        }
    }
    func openOnlineSelection() {
        if let item = selectedItems.first { if item.isFolder { navigate(folders + [item]) } else { openOnline(item, intent: .open) } }
    }
    private func deletePreviewItem(_ item: OneDriveItem, client: any CommanderOnlineClient, epoch: UUID,
                                   completed: @escaping (Bool) -> Void) {
        guard generation == epoch, self.client === client, !busy, commander?.operationInProgress != true,
              (scopedOnlineTrash || commander?.allowForegroundCloudMutation() != false) else { completed(false); return }
        run(transfer: true, historyAction: "delete", scopedMutation: scopedOnlineTrash) { [weak self] in
            guard let self else { completed(false); return }
            do {
                try await self.deleteAndRecord(client, item: item)
            } catch { completed(false); throw error }
            completed(true)
            try await self.load()
        }
    }
    private func browseArchive(_ item: OneDriveItem) {
        guard !busy, let client, onBrowseArchive != nil else { return }
        let epoch = generation
        let parent = currentParentID
        let location = onlineLocation(item.name)
        onActivate?()
        run(activityKey: "file_opening", readOnly: true, retryRead: { [weak self] in self?.browseArchive(item) }) { [weak self] in
            guard let self else { throw CancellationError() }
            let limits = OnlinePreviewLimits(maximumBytes: Int64(SafeArchiveLimits.maximumBytes), timeout: 900, stallTimeout: 30,
                                             requiresListedVersion: true)
            let url = try await client.downloadPreview(item, limits: limits)
            guard let snapshot = OnlineArchiveSnapshot(url: url, location: location) else {
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                throw CommanderArchiveFailure.unreadable
            }
            let validation = Task.detached(priority: .userInitiated) {
                _ = try CommanderNativeArchive.members(snapshot.url, checkCancellation: { try Task.checkCancellation() })
            }
            do {
                try await withTaskCancellationHandler(operation: { try await validation.value }, onCancel: { validation.cancel() })
            } catch let error as CocoaError where error.code == .fileReadCorruptFile || error.code == .fileReadTooLarge {
                throw CommanderArchiveFailure.unreadable
            }
            try Task.checkCancellation()
            guard self.generation == epoch, self.client === client, self.currentParentID == parent,
                  self.viewIfLoaded?.window != nil, self.onBrowseArchive?(snapshot, item) == true else { throw CancellationError() }
            self.forwardArchive = nil
            self.completionNotice = location
        }
    }

    private func openOnline(_ item: OneDriveItem, intent: OnlineFileOpenIntent, opensArchiveInPane: Bool = true) {
#if DEBUG
        tracePreview("intent external=\(intent != .preview) busy=\(busy)")
#endif
        guard !item.isFolder else { return }
        if intent == .open, opensArchiveInPane, CommanderNativeArchive.supports(item.name) {
            browseArchive(item)
            return
        }
        if intent != .chooseApplication, OnlineFileOpenIntent.isMedia(item), (try? OnlinePreviewLimits.forName(item.name).validate(item.size)) != nil,
           !busy, let client, let commander, !commander.operationInProgress, commander.presentedViewController == nil {
            let epoch = generation
            let media = visibleItems.filter(OnlineFileOpenIntent.isMedia)
            commander.openOnlineMedia(item, entries: media.contains(where: { $0.id == item.id }) ? media : [item],
                deletionTitle: deleteTitle, download: { [weak self] candidate, progress in
                    guard let self, self.generation == epoch, self.client === client else { throw CancellationError() }
                    var limits = OnlinePreviewLimits.forName(candidate.name)
#if DEBUG
                    if CommanderRuntimeHooks.isMacUITestHost,
                       self.cloudProfile == nil, self.remoteProfile == nil, candidate.name == "05-Stall.mp4",
                       let root = AppDelegate.macUITestRoot,
                       FileManager.default.fileExists(atPath: root.appendingPathComponent("PreviewGalleryFixture/05-Stall.mp4").path) {
                        limits = .init(maximumBytes: limits.maximumBytes, timeout: 5, stallTimeout: 1)
                    }
#endif
                    limits.reportProgress = progress
                    return try await client.downloadPreview(candidate, limits: limits)
                }, delete: { [weak self] candidate, completed in
                    guard let self else { completed(false); return }
                    self.deletePreviewItem(candidate, client: client, epoch: epoch, completed: completed)
                })
            return
        }
        run(activityKey: "file_opening", retryRead: { [weak self] in
            self?.openOnline(item, intent: intent, opensArchiveInPane: opensArchiveInPane)
        }) { [weak self] in
            guard let self, let client = self.client else { return }
            var limits = OnlinePreviewLimits.forName(item.name)
#if DEBUG
            if !intent.opensSavedCopy(item), CommanderRuntimeHooks.isMacUITestHost,
               let root = AppDelegate.macUITestRoot,
               ProcessInfo.processInfo.arguments.contains("--mac-parity-preview-timeout"),
               !FileManager.default.fileExists(atPath: root.appendingPathComponent("PreviewTimeoutObserved.txt").path) {
                try Data("bounded native preview timeout".utf8).write(to: root.appendingPathComponent("PreviewTimeoutObserved.txt"))
                limits = .init(maximumBytes: limits.maximumBytes, timeout: 0.3, stallTimeout: 0.1)
            }
#endif
            let url = try await intent.download(item, using: client, previewLimits: limits)
#if DEBUG
            self.tracePreview("download complete external=\(intent == .open)")
#endif
            var handedOff = false
            defer { if !handedOff { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) } }
            try Task.checkCancellation()
            if intent.opensSavedCopy(item) {
                // External edits must target a user-saved copy, never an
                // untracked temporary download that may vanish on restart.
                handedOff = true
                try await self.exportDownloadedFile(url, opening: intent == .chooseApplication ? .chooseApplication : .standard)
            } else if let commander = self.commander {
                _ = try await self.availableOperationPresenter()
#if DEBUG
                self.tracePreview("preview handoff presented=\(commander.presentedViewController.map { String(describing: type(of: $0)) } ?? "none")")
#endif
                let epoch = self.generation
                handedOff = true
                commander.previewFile(FileEntry(url: url, parent: nil), releaseDownload: { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) },
                    deletionTitle: self.deleteTitle,
                    openExternally: { [weak self] in
                        guard let self, self.generation == epoch, self.client === client else { return }
                        self.openOnline(item, intent: .open, opensArchiveInPane: false)
                    },
                    deleteEntry: { [weak self] _, completed in
                        guard let self else { completed(false); return }
                        self.deletePreviewItem(item, client: client, epoch: epoch, completed: completed)
                    })
            }
        }
    }
    func copyOnlineSelection(move: Bool) {
        guard hasSelection else { return }
        let pasteboard = UIPasteboard.general
        let marker = Data(UUID().uuidString.utf8)
        pasteboard.setItems([[Self.clipboardType: marker]], options: [.localOnly: true])
        Self.clipboard = (selection, move, .init(changeCount: pasteboard.changeCount, marker: marker))
        commander?.updateGlobalStatus(String(format: L10n.get(move ? "clipboard_cut" : "clipboard_copied"), selectedItems.count))
    }
    private func confirmShareLink(_ item: OneDriveItem) {
        guard let client, !busy, authenticated, item.canShare, selectedIDs == [item.id],
              supportsShareLink(item, client: client) else { return }
        let expectedGeneration = generation
        run(readOnly: true) { [weak self] in
            let account = try await client.accountIdentity()
            guard let self else { return }
            let presenter = try await self.availableOperationPresenter()
            try Task.checkCancellation()
            guard self.generation == expectedGeneration, self.client === client,
                  self.selectedIDs == [item.id], self.viewIfLoaded?.window != nil else { return }
            self.presentShareConfirmation(item, client: client, account: account, generation: expectedGeneration, from: presenter)
        }
    }
    private func supportsShareLink(_ item: OneDriveItem, client: (any CommanderOnlineClient)?) -> Bool {
        if client is OneDriveClient { return item.nativeShareDriveID != nil }
        return (client as? CloudFileClient)?.supportsSharingLink(for: item) == true
    }
    private func presentShareConfirmation(_ item: OneDriveItem, client: any CommanderOnlineClient, account: String,
                                          generation expectedGeneration: UUID, from presenter: UIViewController) {
        let confirmation = UIAlertController(title: L10n.get("cloud_share_confirm_title"),
            message: L10n.get("cloud_share_confirm_message", item.name), preferredStyle: .alert)
        confirmation.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        confirmation.addAction(UIAlertAction(title: L10n.get("cloud_share_create"), style: .default) { [weak self] _ in
            guard let self, self.generation == expectedGeneration, self.client === client, self.selectedIDs == [item.id],
                  self.viewIfLoaded?.window != nil else { return }
            self.run(activityKey: "cloud_share_creating") { [weak self] in
                guard let self else { return }
                let url: URL
                let presenter: UIViewController
                var linkConfirmed = false
                do {
                    if let api = client as? OneDriveClient { url = try await api.createReadOnlyShareLink(item, confirmedAccount: account) }
                    else if let cloud = client as? CloudFileClient { url = try await cloud.createPublicShareLink(item, confirmedAccount: account) }
                    else { throw CloudConnection.failure("cloud_invalid") }
                    linkConfirmed = true
                    presenter = try await self.availableOperationPresenter()
                    try Task.checkCancellation()
                    guard self.generation == expectedGeneration, self.client === client, self.selectedIDs == [item.id] else {
                        throw CancellationError()
                    }
                } catch {
                    let cancelled = Task.isCancelled || error is CancellationError
                    if linkConfirmed || cancelled ||
                        (error as NSError).userInfo[CloudProviderErrors.sharingMayRemainKey] as? Bool == true {
                        let warning = L10n.get("cloud_share_cancel_warning")
                        self.completionNotice = warning
                        if cancelled {
                            self.commander?.enqueueOperationNotice(title: self.locationTitle, message: warning)
                        }
                    }
                    throw error
                }
                let result = UIAlertController(title: L10n.get("cloud_share_link"), message: url.absoluteString, preferredStyle: .alert)
                result.addAction(UIAlertAction(title: L10n.get("cloud_share_copy_link"), style: .default) { _ in UIPasteboard.general.string = url.absoluteString })
                result.addAction(UIAlertAction(title: L10n.get("cloud_share_open_link"), style: .default) { _ in UIApplication.shared.open(url) })
                result.addAction(UIAlertAction(title: L10n.get("cloud_share_close_link"), style: .cancel))
                presenter.present(result, animated: true)
            }
        })
        presenter.present(confirmation, animated: true)
    }
    static func currentClipboard(in pasteboard: UIPasteboard) -> (selection: OneDriveSelection, move: Bool)? {
        guard let stored = clipboard, stored.revision.changeCount == pasteboard.changeCount,
              let marker = pasteboard.data(forPasteboardType: clipboardType),
              stored.revision.matches(changeCount: pasteboard.changeCount, marker: marker) else {
            clipboard = nil
            return nil
        }
        return (stored.selection, stored.move)
    }
    private var client: (any CommanderOnlineClient)?
    var paneTitle = "1"
    var onClose: (() -> Void)?
    var onActivate: (() -> Void)?
    var onStateChanged: (() -> Void)?
    var onBrowseArchive: ((OnlineArchiveSnapshot, OneDriveItem) -> Bool)?

    func suspendForArchive() {
        cancelThumbnails()
        listingRetry?.cancel(); listingRetry = nil
        DesktopBridge.shared?.removeOnlineDragSource(nativeDragSourceID)
    }

    func returnFromArchive(_ item: OneDriveItem) {
        forwardArchive = item
        configureNativeDrag()
        requestVisibleThumbnails()
        updateNavigation()
        onActivate?()
    }
    /// A running foreground operation belongs to the commander, not its tab.
    /// Clear view/session callbacks before unmounting so a late completion
    /// cannot overwrite the replacement pane's location or activation state.
    func detachFromPanePreservingOperation() -> Bool {
        guard commander?.ownsForegroundOperation(self) == true else { return false }
        cancelThumbnails()
        onNavigationSaved = nil
        onClose = nil; onActivate = nil; onStateChanged = nil; onBrowseArchive = nil
        listingRetry?.cancel(); listingRetry = nil
        DesktopBridge.shared?.removeOnlineDragSource(nativeDragSourceID)
        return true
    }
    func cancelPendingWork() {
        cancelThumbnails()
        work?.cancel(); generation = UUID(); readEpoch = UUID()
        listingRetry?.cancel(); listingRetry = nil
        if Self.clipboard?.selection.browser === self { Self.clipboard = nil }
    }
    func refreshOnline() { reload() }
    func refreshVisibility() { applyListingOrder(); rebuildTree() }
    func stepFileSelection(forward: Bool) {
        guard !busy, let row = DesktopInteractionPolicy.adjacentRow(visible: visibleItems.map(\.id),
            selected: selectedIDs, anchor: selectionAnchor, forward: forward) else { return }
        let index = IndexPath(row: row, section: 0)
        tableView.resetSelectionModifiers()
        self.tableView(tableView, didSelectRowAt: index)
        if tableView.cellForRow(at: index) == nil { tableView.scrollToRow(at: index, at: .middle, animated: false) }
    }
    /// Update only presentation: do not reconnect, discard folder history or
    /// recreate controls underneath an active cloud operation.
    func refreshPresentation(darkMode: Bool) {
        guard isViewLoaded else { return }
        overrideUserInterfaceStyle = darkMode ? .dark : .light
        let theme = ViewController.ThemeColors(darkMode: darkMode)
        let accent = UIColor(hex: paneTitle == "1" ? (darkMode ? "#88baff" : "#185bb5") : (darkMode ? "#79dcb9" : "#147454"))
        view.backgroundColor = theme.panelBackground
        accentLine?.backgroundColor = accent
        for column in [treeColumn, filesColumn] {
            column?.backgroundColor = theme.columnBackground
            column?.layer.borderColor = theme.columnBorder.cgColor
        }
        for (header, key) in [(treeHeader, "tree"), (filesHeader, "files")] {
            header?.text = "  " + L10n.get(key)
            header?.backgroundColor = theme.columnHeaderBackground; header?.textColor = accent
        }
        pathLabel.textColor = theme.secondaryText; pathLabel.backgroundColor = theme.pathBackground
        readErrorLabel.textColor = theme.primaryText
        readRetryButton.setTitle(L10n.get("directory_retry"), for: .normal)
        readSignInButton.setTitle(isOneDrive ? microsoftSignInTitle : L10n.get("cloud_repair_connection"), for: .normal)
        pathLabel.layer.borderColor = theme.pathBorder.cgColor; countLabel.textColor = theme.secondaryText
        treeView.backgroundColor = theme.treeBackground; treeView.separatorColor = theme.columnBorder
        tableView.backgroundColor = theme.fileBackground; tableView.separatorColor = theme.columnBorder
        treeDivider?.backgroundColor = theme.columnBorder
        backButton.accessibilityLabel = L10n.get("back"); forwardButton.accessibilityLabel = L10n.get("forward")
        upButton.accessibilityLabel = text("Übergeordneter Ordner", "Parent folder")
        closeButton?.accessibilityLabel = text("Zurück zum lokalen Ordner", "Return to local folder")
        loadingIndicator.accessibilityLabel = L10n.get(activityStatusKey)
        actionButton.setTitle(text("Aktionen", "Actions"), for: .normal)
        navigationItem.leftBarButtonItem?.title = text("Schließen", "Close")
        navigationItem.rightBarButtonItem?.title = text("Aktionen", "Actions")
        filterField.applyTheme(theme, placeholder: L10n.get("filter_names"))
        filterStatus.textColor = theme.secondaryText
        clearFilterButton.setTitle(L10n.get("filter_clear"), for: .normal)
        columnHeader?.rebuild()
        applyListingOrder(); rebuildTree()
    }
    func createOnlineFile() {
        guard !busy, authenticated, commander?.operationInProgress != true, presentedViewController == nil else { return }
        let alert = UIAlertController(title: L10n.get("new_file"), message: nil, preferredStyle: .alert)
        alert.addTextField { $0.text = L10n.get("new_file_default"); $0.accessibilityIdentifier = "NewFileName" }
        alert.addAction(UIAlertAction(title: L10n.get("new_file"), style: .default) { [weak self, weak alert] _ in
            guard let self else { return }
            let name = alert?.textFields?.first?.text ?? ""
            guard SafeFileOperations.validNewFileName(name) else { self.error(L10n.get("invalid_file_name")); return }
            self.run(transfer: true, historyAction: "new_file") { [weak self] in
                guard let self, let client = self.client else { return }
#if targetEnvironment(macCatalyst)
                guard let commander = self.commander else { throw OneDriveFailure.message(L10n.get("history_store_error")) }
                try commander.requireDurableOperationHistory()
#endif
                let parent = self.folders.last?.id, location = self.onlineLocation(name)
                self.activeOperationPaths = (location, location)
                let account = try await client.accountIdentity()
                let container = FileManager.default.temporaryDirectory.appendingPathComponent("OpenCommander-NewFile-" + UUID().uuidString)
                try FileManager.default.createDirectory(at: container, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                defer { try? FileManager.default.removeItem(at: container) }
                let staged = container.appendingPathComponent(name)
                try Data().write(to: staged, options: .withoutOverwriting)
                let job = try await PendingCloudUpload.prepare(staged, source: location, client: client, parent: parent,
                                                              account: account, actionKey: "new_file")
                let undo = try await PendingCloudUpload.resume(job, client: client)
                self.record(L10n.get("new_file"), source: location, destination: location, undo: undo)
                try self.finishCheckpoint { try PendingCloudUpload.finish(job) }
                try await self.load()
            }
        })
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        present(alert, animated: true)
    }
    func createOnlineFolder() { guard !busy, authenticated else { return }; namePrompt(item: nil) }
    func showOnlineActions() { actions() }
    func navigateOnlineParent() {
        guard !folders.isEmpty else { return }
        navigate(Array(folders.dropLast()))
    }
    func navigateOnlineBack() { if let path = backHistory.last { navigate(path, history: -1) } }
    func navigateOnlineForward() {
        if let archive = forwardArchive { browseArchive(archive) }
        else if let path = forwardHistory.last { navigate(path, history: 1) }
    }
    private var items: [OneDriveItem] = []
    private let thumbnailCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 128
        cache.totalCostLimit = 2 * 1024 * 1024
        return cache
    }()
    private var thumbnailRequests = Set<UUID>()
    private var thumbnailListing: UUID?
    private var thumbnailsEnabled = true
#if DEBUG
    private var thumbnailStressFixture = false
#endif
    private var folders: [OneDriveItem] = []
    var initialFolderNames: [String]?
    var onNavigationSaved: (([String]) -> Void)?
    private var work: Task<Void, Never>?
    private var busy = false
    private var listingWorkID: UUID?
    private var authenticated = false
    private var canNavigateFolders: Bool { authenticated && (!busy || listingWorkID != nil) }
    private let readErrorBox = UIStackView()
    private let readErrorLabel = UILabel()
    private let readPasswordButton = UIButton(type: .system)
    private let readRetryButton = UIButton(type: .system)
    private let readRebindButton = UIButton(type: .system)
    private let readSignInButton = UIButton(type: .system)
    private var retryReadAction: (() -> Void)?
    private let message = UILabel()
    private let listingWarning = UILabel()
    private var listingObserver: NSObjectProtocol?
    private var listingRetry: DispatchWorkItem?
    private var listingRetryBudget = DirectoryListingRetry()
    private var readEpoch = UUID()
    private var accessFailureRevision = UUID()
    private var dropHoverWork: DispatchWorkItem?
    private let dropIndicator = CommanderDropIndicator()
    private var dropTreeRead: Task<Void, Never>?
    private var dropHoverKey: String?
    private var dropScrollTimer: Timer?
    private weak var dropTable: UITableView?
    private var dropSession: UIDropSession?
    private var nativeDropPoint: CGPoint?
    private var signingIn = false
    var opensMicrosoftSignIn = false
    private let signInControls = UIStackView()
    private var microsoftBrowserAttempt: (id: UUID, url: URL, code: String)?
    private weak var resizingColumns: UIStackView?
    private weak var resizingTree: UIView?
    private var treeWidthConstraint: NSLayoutConstraint?
    private var treeFraction: CGFloat = 0.28
    private weak var treeViewport: CommanderTreeViewport?
    private let clientIDKey = "OneDriveApplicationClientID"
    private var german: Bool { (UserDefaults.commander.string(forKey: "language") ?? Locale.current.language.languageCode?.identifier ?? "en").hasPrefix("de") }
    private func text(_ de: String, _ en: String) -> String { german ? de : en }
    init(remote: RemoteConnection? = nil, cloud: CloudConnection? = nil) { remoteProfile = remote; cloudProfile = cloud; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit {
        if let listingObserver { NotificationCenter.default.removeObserver(listingObserver) }
        listingRetry?.cancel(); dropHoverWork?.cancel(); dropTreeRead?.cancel(); dropScrollTimer?.invalidate()
        for url in previewURLs { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        if let pendingExport { try? FileManager.default.removeItem(at: pendingExport.file.deletingLastPathComponent()) }
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        title = locationTitle
        isModalInPresentation = true
        buildCommanderLayout()
        tableView.accessibilityIdentifier = "OneDriveOnlineFiles"
        message.numberOfLines = 0; message.textAlignment = .center
        message.textColor = .secondaryLabel
        message.accessibilityIdentifier = "OneDriveOnlineStatus"
        tableView.backgroundView = message
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: text("Schließen", "Close"), style: .done, target: self, action: #selector(close))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: text("Aktionen", "Actions"), style: .plain, target: self, action: #selector(actions))
        refreshControl = UIRefreshControl()
        refreshControl?.addTarget(self, action: #selector(reload), for: .valueChanged)
        tableView.refreshControl = refreshControl
        for list in [tableView, treeView] { list.dragDelegate = self; list.dropDelegate = self; list.dragInteractionEnabled = DesktopBridge.shared == nil }
        configureNativeDrag()
        directoryMenu = CommanderDirectoryMenu(table: tableView) { [weak self] in
            guard let self else { return nil }
            self.onActivate?(); self.view.endEditing(true)
            let idle = !self.busy && self.commander?.operationInProgress != true
            let writable: UIMenuElement.Attributes = idle && self.authenticated ? [] : .disabled
            return UIMenu(children: [
                UIAction(title: L10n.get("new_folder"), image: UIImage(systemName: "folder.badge.plus"), attributes: writable) { [weak self] _ in self?.createOnlineFolder() },
                UIAction(title: L10n.get("new_file"), image: UIImage(systemName: "doc.badge.plus"), attributes: writable) { [weak self] _ in self?.createOnlineFile() },
                UIAction(title: L10n.get("paste"), image: UIImage(systemName: "doc.on.clipboard"), attributes: writable) { [weak self] _ in self?.commander?.pasteClipboard() },
                UIAction(title: L10n.get("refresh"), image: UIImage(systemName: "arrow.clockwise"), attributes: idle ? [] : .disabled) { [weak self] _ in self?.refreshOnline() },
                UIAction(title: L10n.get("commander_search"), image: UIImage(systemName: "magnifyingglass"), attributes: writable) { [weak self] _ in self?.commander?.showCommanderSearch() },
                UIAction(title: L10n.get("directory_copy_path")) { [weak self] _ in UIPasteboard.general.string = self?.onlineLocation() }
            ])
        }
#if DEBUG
        if installPreviewTestClient() { installListingObserver(); reload(); return }
#endif
        if let cloudProfile {
            client = CloudFileClient.browserClient(cloudProfile)
            installListingObserver(); reload(); return
        }
        if let remoteProfile {
            client = RemoteFileClient(remoteProfile)
            installListingObserver(); reload(); return
        }
        let id = UserDefaults.commander.string(forKey: clientIDKey) ?? Bundle.main.object(forInfoDictionaryKey: "OneDriveClientID") as? String ?? ""
        if OneDriveClient.validClientID(id) {
            client = OneDriveClient.browserClient(clientID: id)
            installListingObserver()
            do {
                if !opensMicrosoftSignIn, try client?.hasSavedLogin() == true { reload() }
                else { offerMicrosoftSignIn() }
            } catch {
                // The Keychain can still be unlocking after login. Directory
                // recovery can retry this read and handle genuine sign-in failures.
                reload()
            }
        } else {
            offerMicrosoftSignIn(text("Zum Verbinden fehlt die Microsoft-App-ID.", "A Microsoft application ID is required to connect."))
        }
    }
#if DEBUG
    private func tracePreview(_ message: String) {
        guard CommanderRuntimeHooks.isMacUITestHost,
              let root = AppDelegate.macUITestRoot else { return }
        let url = root.appendingPathComponent("PreviewIntents.log")
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        if let file = try? FileHandle(forWritingTo: url) {
            defer { try? file.close() }
            _ = try? file.seekToEnd()
            try? file.write(contentsOf: Data((String(format: "%.3f ", ProcessInfo.processInfo.systemUptime) + message + "\n").utf8))
        }
    }
    private func traceThumbnail(_ stage: String) {
        guard let root = AppDelegate.macUITestRoot,
              FileManager.default.fileExists(atPath: root.appendingPathComponent("TraceThumbnails.txt").path) else { return }
        let provider = cloudProfile?.kind ?? (isOneDrive ? "onedrive-native" : "remote")
        tracePreview("live-thumbnail \(provider) \(stage)")
    }
    /// Isolated UI fixture only: no real account, configuration or network.
    private func installPreviewTestClient() -> Bool {
        guard CommanderRuntimeHooks.isMacUITestHost,
              let root = AppDelegate.macUITestRoot else { return false }
        if ProcessInfo.processInfo.arguments.contains("--mac-parity-cloud-sharing") {
            guard cloudProfile == nil, remoteProfile == nil else { return false }
            return installSharingTestClient(root)
        }
        if ProcessInfo.processInfo.arguments.contains("--mac-parity-native-throttle") {
            guard cloudProfile == nil, remoteProfile == nil else { return false }
            NativeGraphThrottleFixture.root = root
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [NativeGraphThrottleFixture.self]
            configuration.urlCache = nil; configuration.httpCookieStorage = nil
            let id = "03DAA804-11BF-4E44-9EC6-3C8F68B5C549"
            client = OneDriveClient.browserClient(clientID: id) {
                OneDriveClient(clientID: id, session: URLSession(configuration: configuration),
                               store: NativeGraphFixtureTokens(ready: !NativeGraphThrottleFixture.hasDeviceFixture(at: root)))
            }
            thumbnailsEnabled = false
            return true
        }
        let galleryRoot = root.appendingPathComponent("PreviewGalleryFixture", isDirectory: true)
        let gallery = cloudProfile == nil && remoteProfile == nil &&
            FileManager.default.fileExists(atPath: galleryRoot.path)
        guard gallery || ProcessInfo.processInfo.arguments.contains("--mac-parity-online-preview") else { return false }
        thumbnailStressFixture = FileManager.default.fileExists(atPath: root.appendingPathComponent("ThumbnailStressFixture.txt").path)
        thumbnailsEnabled = thumbnailStressFixture
        let stressFiles = thumbnailStressFixture ? (1...48).map { String(format: "Thumbnail-%03d.png", $0) } : []
        let galleryFiles = ["01-Slow.png", "02-Fast.png", "03-Slow.png", "04-Playback.mp4", "05-Stall.mp4"] + stressFiles
        let bytes = Data("Synthetic cloud preview: Grüße 日本語 👋\n".utf8)
        let profile = cloudProfile ?? CloudConnection(name: "Preview fixture", kind: "drive", remote: "fixture", configPath: root.appendingPathComponent("unused.conf").path)
        var pending: [String: Task<Void, Never>] = [:]
        let simulateOutage = ProcessInfo.processInfo.arguments.contains("--mac-parity-online-offline")
        let largeMedia = ProcessInfo.processInfo.arguments.contains("--mac-parity-online-large")
        let restorePathFixture = ProcessInfo.processInfo.arguments.contains("--mac-parity-online-restore-path")
        if restorePathFixture { initialFolderNames = ["Saved folder"] }
        var listRequests = 0
        var downloadRequests = 0
        client = CloudFileClient(profile, transport: { [weak self] id, _, operation, path, _, local, complete in
            if operation == "download" {
                try? Data("synthetic download requested".utf8).write(to: root.appendingPathComponent("PreviewAnyDownload.txt"))
            }
            if operation == "list", restorePathFixture {
                self?.tracePreview("restore path listing \(path.isEmpty ? "root" : path)")
                if path == "Saved folder", FileManager.default.fileExists(atPath: root.appendingPathComponent("RestorePathUnavailable.txt").path) {
                    complete(nil, CloudProviderErrors.temporary("cloud_google_quota", cooldown: 11)); return
                }
                let reply = path.isEmpty
                    ? #"[{"Name":"Saved folder","Path":"Saved folder","Size":-1,"IsDir":true,"ID":"saved-folder"}]"#
                    : #"[{"Name":"Restored.txt","Path":"Restored.txt","Size":12,"IsDir":false,"ID":"saved-file"}]"#
                complete(Data(reply.utf8), nil)
                return
            }
            if operation == "list", path.isEmpty {
                listRequests += 1
                try? Data(String(listRequests).utf8).write(to: root.appendingPathComponent("PreviewListRequests.txt"), options: .atomic)
                if ProcessInfo.processInfo.arguments.contains("--mac-parity-online-binding"),
                   FileManager.default.fileExists(atPath: root.appendingPathComponent("BindingChanged.txt").path) {
                    complete(nil, CloudConnection.failure("cloud_config_changed")); return
                }
                if FileManager.default.fileExists(atPath: root.appendingPathComponent("PreviewQuota.txt").path) {
                    complete(nil, CloudProviderErrors.temporary("cloud_google_quota", cooldown: 10)); return
                }
                if FileManager.default.fileExists(atPath: root.appendingPathComponent("PreviewSignInExpired.txt").path) {
                    complete(nil, CloudProviderErrors.classify(Data("invalid_grant".utf8))); return
                }
                if simulateOutage && FileManager.default.fileExists(atPath: root.appendingPathComponent("PreviewOffline.txt").path) {
                    complete(nil, CloudConnection.failure("cloud_request_failed")); return
                }
                let item: [String: Any] = ["Name": "Proof.txt", "Path": "Proof.txt", "Size": bytes.count,
                    "IsDir": false, "ModTime": "2026-10-25T09:00:00Z", "ID": "proof"]
                var entries = [item]
                if gallery {
                    entries = galleryFiles.compactMap { name in
                        let url = galleryRoot.appendingPathComponent(name)
                        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return nil }
                        var entry: [String: Any] = ["Name": name, "Path": name, "Size": size, "IsDir": false,
                            "ID": name, "ModTime": "2026-10-25T09:00:00Z"]
                        if name.hasPrefix("Thumbnail-"), size <= 1024 * 1024,
                           let data = try? Data(contentsOf: url), data.count == size {
                            entry["Hashes"] = ["sha256": SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()]
                        }
                        return entry
                    }
                    if self?.thumbnailStressFixture == true {
                        entries.append(["Name": "Empty thumbnail folder", "Path": "Empty thumbnail folder",
                                        "Size": -1, "IsDir": true, "ID": "thumbnail-empty"])
                    }
                    if entries.contains(where: { $0["Name"] as? String == "04-Playback.mp4" }) {
                        let oversized = "06-Oversize.mp4"
                        entries.append(["Name": oversized, "Path": oversized, "Size": Int64(2) * 1024 * 1024 * 1024 + 1,
                            "IsDir": false, "ID": oversized])
                    }
                }
                if largeMedia {
                    let largeSize = Int64(2) * 1024 * 1024 * 1024 + 1
                    entries += [("Huge.png", Int64(128 * 1024 * 1024 + 1)), ("Huge.mp4", largeSize), ("Huge.txt", largeSize)].map { name, size in
                        ["Name": name, "Path": name, "Size": size, "IsDir": false, "ID": name] as [String: Any]
                    }
                }
                complete(try? JSONSerialization.data(withJSONObject: entries), nil)
            } else if operation == "list", path == "Empty thumbnail folder", self?.thumbnailStressFixture == true {
                complete(Data("[]".utf8), nil)
            } else if operation == "download", largeMedia, path == "Huge.txt", let local,
                      local.lastPathComponent == path,
                      local.deletingLastPathComponent().lastPathComponent.hasPrefix("OpenCommander-Remote-") {
                do {
                    try Data("OpenCommander test header\n".utf8).write(to: local)
                    let handle = try FileHandle(forWritingTo: local)
                    defer { try? handle.close() }
                    try handle.seek(toOffset: 2 * 1024 * 1024 * 1024)
                    try handle.write(contentsOf: Data([0x5a]))
                    try Data(local.path.utf8).write(to: root.appendingPathComponent("PreviewDownloadPath.txt"), options: .atomic)
                    complete(Data(), nil)
                } catch { complete(nil, error as NSError) }
            } else if RcloneCommandPlan.downloadOperations.contains(operation),
                      path == "Proof.txt" || (gallery && galleryFiles.contains(path)), let local,
                      local.lastPathComponent == path,
                      local.deletingLastPathComponent().lastPathComponent.hasPrefix("OpenCommander-Remote-") {
                downloadRequests += 1
                let requestNumber = downloadRequests
                let partialPayload = ProcessInfo.processInfo.arguments.contains("--mac-parity-independent-delete")
                try? Data(local.path.utf8).write(to: root.appendingPathComponent("PreviewDownloadPath.txt"), options: .atomic)
                pending[id] = Task { @MainActor in
                    defer { pending.removeValue(forKey: id) }
                    do {
                        if gallery {
                            let source = galleryRoot.appendingPathComponent(path)
                            try Data(local.path.utf8).write(to: galleryRoot.appendingPathComponent(path + ".staging"), options: .atomic)
                            self?.tracePreview("gallery started \(path)")
                            if path.hasSuffix(".mp4") {
                                let data = try Data(contentsOf: source)
                                try data.prefix(data.count / 3).write(to: local, options: .atomic)
                                let delay: UInt64 = path == "05-Stall.mp4" ? 12 : 5
                                try await Task.sleep(nanoseconds: delay * 1_000_000_000)
                                try Task.checkCancellation()
                                try data.write(to: local, options: .atomic)
                            } else {
                                let delay: UInt64 = path.hasPrefix("Thumbnail-") ? 750_000_000 : path == "02-Fast.png" ? 50_000_000 : 12_000_000_000
                                try await Task.sleep(nanoseconds: delay)
                                try Task.checkCancellation()
                                try FileManager.default.copyItem(at: source, to: local)
                            }
                            self?.tracePreview("gallery completed \(path)")
                            complete(Data(), nil)
                            return
                        }
                        self?.tracePreview("fixture download started")
                        try await Task.sleep(nanoseconds: 5_000_000_000)
                        // Only this DEBUG fixture backend can hold its own
                        // response while native acceptance navigates elsewhere.
                        let hold = root.appendingPathComponent("HoldPreviewDownload.txt")
                        if partialPayload, requestNumber == 3, FileManager.default.fileExists(atPath: hold.path) {
                            // A real partial payload, not just a queued/planning
                            // label. The native test verifies these exact bytes
                            // remain held while an independent deletion finishes.
                            try Data(bytes.prefix(bytes.count / 2)).write(to: local, options: .atomic)
                            try Data(local.path.utf8).write(to: root.appendingPathComponent("CloudPayloadDownloadReady.txt"), options: .atomic)
                        }
                        let deadline = Date().addingTimeInterval(60)
                        while FileManager.default.fileExists(atPath: hold.path), Date() < deadline,
                              !partialPayload || requestNumber == 3 {
                            try await Task.sleep(nanoseconds: 100_000_000)
                        }
                        try Task.checkCancellation()
                        if FileManager.default.fileExists(atPath: root.appendingPathComponent("PreviewDownloadFailure.txt").path) {
                            throw CloudConnection.failure("cloud_request_failed")
                        }
                        try bytes.write(to: local, options: .atomic)
                        self?.tracePreview("fixture download completed")
                        complete(Data(), nil)
                    } catch {
                        if gallery && Task.isCancelled { self?.tracePreview("gallery cancelled \(path)") }
                        complete(nil, error as NSError)
                    }
                }
            } else { complete(nil, CloudConnection.failure("cloud_invalid")) }
        }, cancel: { id in Task { @MainActor in pending[id]?.cancel() } })
        return true
    }
    private func installSharingTestClient(_ root: URL) -> Bool {
        guard let scenario = try? String(contentsOf: root.appendingPathComponent("SharingScenario.txt"), encoding: .utf8),
              ["timeout", "confirmed", "confirmed-late", "denied", "cancel"].contains(scenario) else { return false }
        let identity = "owned-sharing-fixture"
        let profile = CloudConnection(name: "Sharing fixture", kind: "drive", remote: "fixture",
                                      configPath: root.appendingPathComponent("unused.conf").path)
        let listing = Data(#"[{"Name":"Proof.txt","Path":"Proof.txt","Size":12,"IsDir":false,"ID":"proof","ModTime":"2026-10-25T09:00:00Z"}]"#.utf8)
        let proof = CloudStorageRoot(configurationIdentity: identity, namespace: "gdrive:" + String(repeating: "a", count: 64),
            components: ["Proof.txt"], entryExists: true, entryProviderID: "proof", entryParentProviderID: "owned-root", entryIsDirectory: false)
        var requests = 0
        var pendingCancellation: [String: (Data?, NSError?) -> Void] = [:]
        thumbnailsEnabled = false
        client = CloudFileClient(profile, transport: { requestID, _, operation, path, destination, local, complete in
            switch (operation, path, destination, local) {
            case ("list", "", nil, nil):
                complete(listing, nil)
            case ("storage-entry", "Proof.txt", nil, nil):
                do { complete(try JSONEncoder().encode(proof), nil) }
                catch { complete(nil, error as NSError) }
            case ("link", "Proof.txt", let target?, nil):
                guard let selection = try? JSONDecoder().decode(CloudShareTarget.self, from: Data(target.utf8)),
                      selection.configurationIdentity == identity, selection.objectID == "proof",
                      !selection.isDirectory else {
                    complete(nil, CloudConnection.failure("cloud_invalid"))
                    return
                }
                requests += 1
                do {
                    try Data(String(requests).utf8).write(to: root.appendingPathComponent("SharingRequests.txt"), options: .atomic)
                    if scenario == "cancel" {
                        pendingCancellation[requestID] = complete
                    } else if scenario == "confirmed" {
                        complete(Data("https://drive.google.com/file/d/synthetic/view\n".utf8), nil)
                    } else if scenario == "confirmed-late" {
                        let hold = root.appendingPathComponent("HoldSharingResponse.txt")
                        Task { @MainActor in
                            let deadline = ContinuousClock.now.advanced(by: .seconds(30))
                            while FileManager.default.fileExists(atPath: hold.path), ContinuousClock.now < deadline {
                                try? await Task.sleep(for: .milliseconds(50))
                            }
                            if FileManager.default.fileExists(atPath: hold.path) {
                                complete(nil, CloudProviderErrors.sharingFailure(CloudProviderErrors.temporary("cloud_timeout"), afterLaunch: true))
                            } else {
                                complete(Data("https://drive.google.com/file/d/synthetic/view\n".utf8), nil)
                            }
                        }
                    } else if scenario == "denied" {
                        complete(nil, CloudProviderErrors.sharingFailure(CloudProviderErrors.temporary("cloud_rate_limited"), afterLaunch: true))
                    } else {
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 900_000_000)
                            complete(nil, CloudProviderErrors.sharingFailure(CloudProviderErrors.temporary("cloud_timeout"), afterLaunch: true))
                        }
                    }
                } catch { complete(nil, error as NSError) }
            default:
                complete(nil, CloudConnection.failure("cloud_invalid"))
            }
        }, cancel: { requestID in
            Task { @MainActor in
                pendingCancellation.removeValue(forKey: requestID)?(nil, CancellationError() as NSError)
            }
        }, configurationIdentity: { identity })
        return true
    }
#endif
    private func installListingObserver() {
        if let listingObserver { NotificationCenter.default.removeObserver(listingObserver) }
        listingObserver = NotificationCenter.default.addObserver(forName: OneDriveClient.listingChanged, object: nil, queue: .main) { [weak self] note in
            // NotificationCenter delivers on OperationQueue.main. Preserve
            // synchronous login/mutation ordering while declaring that executor.
            MainActor.assumeIsolated {
            guard let self, note.object as? String == self.client?.clientID else { return }
            if let error = note.userInfo?["accessError"] as? Error {
                self.showAccountAccessFailure(error, bindingChanged: note.userInfo?["bindingChanged"] as? Bool == true)
                return
            }
            // A provider reply may already be waiting to update the pane
            // when a peer changes the directory. Invalidate that UI reply too.
            self.readEpoch = UUID()
            if note.userInfo?["accountChanged"] as? Bool == true {
                if !self.signingIn { self.work?.cancel() }
                self.resetAccountView()
                do {
                    self.authenticated = try self.client?.hasSavedLogin() == true
                    if !self.authenticated { self.offerMicrosoftSignIn(OneDriveFailure.signInRequired.localizedDescription) }
                } catch {
                    // The account notification can arrive while Keychain is
                    // unlocking. Retry the read instead of offering sign-in.
                    if !self.signingIn { self.scheduleListingRefresh(after: 0.1) }
                }
                self.applyListingOrder(); self.rebuildTree()
                if self.authenticated && !self.signingIn { self.scheduleListingRefresh(after: 0.1) }
                return
            }
            guard self.authenticated else { return }
            self.treeChildren.removeAll()
            if let id = note.userInfo?["recycledItemID"] as? String, self.items.contains(where: { $0.id == id }) {
                self.items.removeAll { $0.id == id }
                self.selectedIDs.remove(id)
                self.treeChildren[self.key(self.folders)] = self.items
                self.applyListingOrder()
                self.rebuildTree()
                self.onStateChanged?()
            }
            self.scheduleListingRefresh(after: 0.1)
            }
        }
    }
    private func buildCommanderLayout() {
        let theme = palette
        view.backgroundColor = theme.panelBackground
        let shell = UIStackView()
        shell.axis = .vertical; shell.spacing = 8
        let dark = traitCollection.userInterfaceStyle == .dark
        let accent = UIColor(hex: paneTitle == "1" ? (dark ? "#88baff" : "#185bb5") : (dark ? "#79dcb9" : "#147454"))
        let accentLine = UIView(); accentLine.backgroundColor = accent
        self.accentLine = accentLine
        accentLine.heightAnchor.constraint(equalToConstant: 3).isActive = true
        shell.addArrangedSubview(accentLine)
        shell.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(shell)
        NSLayoutConstraint.activate([
            shell.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            shell.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            shell.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
            shell.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -4)
        ])
        let pathRow = UIStackView(); pathRow.spacing = 6; pathRow.alignment = .center
        backButton.accessibilityIdentifier = "OnlineBack-\(paneTitle)"
        forwardButton.accessibilityIdentifier = "OnlineForward-\(paneTitle)"
        upButton.accessibilityIdentifier = "OnlineParent-\(paneTitle)"
        for (button, symbol, label, action) in [(backButton, "chevron.left", L10n.get("back"), { [weak self] in self?.navigateOnlineBack() }),
            (forwardButton, "chevron.right", L10n.get("forward"), { [weak self] in self?.navigateOnlineForward() }),
            (upButton, "arrow.up", text("Übergeordneter Ordner", "Parent folder"), { [weak self] in self?.navigateOnlineParent() })] {
            button.setImage(UIImage(systemName: symbol), for: .normal)
            button.accessibilityLabel = label
            button.addAction(UIAction { _ in action() }, for: .touchUpInside)
            button.widthAnchor.constraint(equalToConstant: 28).isActive = true
            pathRow.addArrangedSubview(button)
        }
        pathLabel.font = .systemFont(ofSize: 11); pathLabel.textColor = theme.secondaryText
        pathLabel.backgroundColor = theme.pathBackground; pathLabel.layer.cornerRadius = 8
        pathLabel.layer.borderWidth = 1; pathLabel.layer.borderColor = theme.pathBorder.cgColor
        pathLabel.lineBreakMode = .byTruncatingMiddle; pathLabel.accessibilityIdentifier = "OneDriveOnlinePath"
        pathLabel.heightAnchor.constraint(equalToConstant: 44).isActive = true
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pathRow.addArrangedSubview(pathLabel)
        countLabel.font = .systemFont(ofSize: 11); countLabel.textColor = theme.secondaryText
        pathRow.addArrangedSubview(countLabel)
        loadingIndicator.accessibilityIdentifier = "OneDriveLoading"
        loadingIndicator.accessibilityLabel = L10n.get("directory_loading")
        pathRow.addArrangedSubview(loadingIndicator)
        actionButton.setTitle(text("Aktionen", "Actions"), for: .normal)
        actionButton.titleLabel?.font = .systemFont(ofSize: 11)
        actionButton.addTarget(self, action: #selector(actions), for: .touchUpInside)
        pathRow.addArrangedSubview(actionButton)
        let closeButton = UIButton(type: .system); closeButton.setImage(UIImage(systemName: "xmark"), for: .normal)
        self.closeButton = closeButton
        closeButton.accessibilityIdentifier = "OnlineClose-\(paneTitle)"
        closeButton.accessibilityLabel = text("Zurück zum lokalen Ordner", "Return to local folder")
        closeButton.addTarget(self, action: #selector(close), for: .touchUpInside)
        closeButton.widthAnchor.constraint(equalToConstant: 28).isActive = true
        pathRow.addArrangedSubview(closeButton); shell.addArrangedSubview(pathRow)
        listingWarning.numberOfLines = 0; listingWarning.font = .systemFont(ofSize: 11)
        listingWarning.textColor = .systemOrange; listingWarning.isHidden = true
        listingWarning.accessibilityIdentifier = "OnlineCachedListingWarning"
        shell.addArrangedSubview(listingWarning)
        if isOneDrive {
            let reopen = UIButton(type: .system), cancelSignIn = UIButton(type: .system)
            reopen.setTitle(text("Code erneut kopieren und Browser öffnen", "Copy code and reopen browser"), for: .normal)
            reopen.accessibilityIdentifier = "OneDriveReopenSignIn"
            reopen.addAction(UIAction { [weak self] _ in self?.openMicrosoftBrowser() }, for: .touchUpInside)
            cancelSignIn.setTitle(L10n.get("cancel"), for: .normal)
            cancelSignIn.accessibilityIdentifier = "OneDriveCancelSignIn"
            cancelSignIn.addAction(UIAction { [weak self] _ in self?.work?.cancel() }, for: .touchUpInside)
            signInControls.axis = .vertical
            signInControls.addArrangedSubview(reopen)
            signInControls.addArrangedSubview(cancelSignIn)
            signInControls.isHidden = true
            shell.addArrangedSubview(signInControls)
        }
        readErrorBox.axis = .vertical; readErrorBox.spacing = 6; readErrorBox.isHidden = true
        readErrorLabel.numberOfLines = 0; readErrorLabel.font = .systemFont(ofSize: 12)
        readErrorLabel.textColor = theme.primaryText
        readErrorLabel.accessibilityIdentifier = "OnlineReadError-\(paneTitle)"
        readRetryButton.setTitle(L10n.get("directory_retry"), for: .normal)
        readRetryButton.accessibilityIdentifier = "OnlineReadRetry-\(paneTitle)"
        readRetryButton.addAction(UIAction { [weak self] _ in
            guard let self, !self.busy, self.commander?.operationInProgress != true else { return }
            self.onActivate?(); self.view.endEditing(true)
            if let retry = self.retryReadAction { retry() } else { self.reload() }
        }, for: .touchUpInside)
        readErrorBox.addArrangedSubview(readErrorLabel); readErrorBox.addArrangedSubview(readRetryButton)
        readRebindButton.setTitle(L10n.get("cloud_binding_reconfirm"), for: .normal)
        readRebindButton.accessibilityIdentifier = "OnlineConfirmBinding-\(paneTitle)"
        readRebindButton.isHidden = true
        readRebindButton.addAction(UIAction { [weak self] _ in
            guard let self, !self.busy, let profile = self.cloudProfile else { return }
            self.onActivate?()
            self.commander?.requestCloudBindingConfirmation(profile)
        }, for: .touchUpInside)
        readErrorBox.addArrangedSubview(readRebindButton)
        readSignInButton.setTitle(L10n.get(isOneDrive ? "onedrive_open_online" : "cloud_choose_config"), for: .normal)
        readSignInButton.accessibilityIdentifier = "OnlineSignInRecovery-\(paneTitle)"
        readSignInButton.isHidden = true
        readSignInButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if self.isOneDrive { self.connect(); return }
            guard !self.busy, self.commander?.operationInProgress != true else { return }
            self.onActivate?()
            if let profile = self.cloudProfile { self.commander?.showCloudRepairActions(profile) }
        }, for: .touchUpInside)
        readErrorBox.addArrangedSubview(readSignInButton)
        readPasswordButton.setTitle(L10n.get("remote_password_prompt"), for: .normal)
        readPasswordButton.accessibilityIdentifier = "OnlineServerPassword-\(paneTitle)"
        readPasswordButton.isHidden = true
        readPasswordButton.addAction(UIAction { [weak self] _ in self?.promptForServerPassword() }, for: .touchUpInside)
        readErrorBox.addArrangedSubview(readPasswordButton)
        shell.addArrangedSubview(readErrorBox)
        let columns = UIStackView(); columns.axis = .horizontal; columns.spacing = 6
        func column(_ title: String) -> UIStackView {
            let stack = UIStackView(); stack.axis = .vertical
            stack.backgroundColor = theme.columnBackground; stack.layer.cornerRadius = 10
            stack.layer.borderWidth = 1; stack.layer.borderColor = theme.columnBorder.cgColor; stack.clipsToBounds = true
            let header = UILabel(); header.text = "  " + title; header.font = .boldSystemFont(ofSize: 12)
            header.backgroundColor = theme.columnHeaderBackground; header.textColor = accent
            header.heightAnchor.constraint(equalToConstant: 32).isActive = true
            stack.addArrangedSubview(header); return stack
        }
        let treeColumn = column(L10n.get("tree")), fileColumn = column(L10n.get("files"))
        self.treeColumn = treeColumn; filesColumn = fileColumn
        treeHeader = treeColumn.arrangedSubviews.first as? UILabel
        filesHeader = fileColumn.arrangedSubviews.first as? UILabel
        treeView.dataSource = self; treeView.delegate = self; treeView.rowHeight = 44
        treeView.backgroundColor = theme.treeBackground; treeView.separatorColor = theme.columnBorder
        treeView.accessibilityIdentifier = "OneDriveOnlineTree"
        let viewport = CommanderTreeViewport(table: treeView, identifier: "OneDriveTreeHorizontal")
        treeViewport = viewport
        treeColumn.addArrangedSubview(CommanderVerticalScrollArea(treeView, viewport: viewport))
        filterField.applyTheme(theme, placeholder: L10n.get("filter_names"))
        filterField.clearButtonMode = .always; filterField.font = .systemFont(ofSize: 12)
        filterField.accessibilityIdentifier = "OneDriveOnlineFilter"
        filterField.addAction(UIAction { [weak self] _ in self?.onActivate?(); self?.applyListingOrder() }, for: .editingChanged)
        fileColumn.addArrangedSubview(filterField)
        filterStatus.font = .systemFont(ofSize: 11); filterStatus.numberOfLines = 0
        filterStatus.isHidden = true; clearFilterButton.isHidden = true
        filterStatus.accessibilityIdentifier = "OnlineFilterStatus-\(paneTitle)"
        clearFilterButton.setTitle(L10n.get("filter_clear"), for: .normal)
        clearFilterButton.accessibilityIdentifier = "OnlineClearFilter-\(paneTitle)"
        clearFilterButton.addAction(UIAction { [weak self] _ in self?.filterField.text = ""; self?.applyListingOrder() }, for: .touchUpInside)
        let filterRow = UIStackView(arrangedSubviews: [filterStatus, clearFilterButton]); filterRow.spacing = 8
        fileColumn.addArrangedSubview(filterRow)
        let sortRow = CommanderColumnHeader(prefix: paneTitle) { [weak self] index in
            guard let self else { return }
            self.ascending = self.sortField == index ? !self.ascending : true
            self.onActivate?()
            self.sortField = index
            self.applyListingOrder()
        }
        columnHeader = sortRow
        tableView.dataSource = self; tableView.delegate = self; tableView.rowHeight = 44
        tableView.backgroundColor = theme.fileBackground; tableView.separatorColor = theme.columnBorder
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(openDoubleTappedItem)); doubleTap.numberOfTapsRequired = 2
        doubleTap.cancelsTouchesInView = true; doubleTap.delaysTouchesEnded = false; tableView.addGestureRecognizer(doubleTap)
        let fileViewport = CommanderTreeViewport(table: tableView,
            identifier: "OnlineFileHorizontal-\(paneTitle)", header: sortRow, minimumWidth: CommanderFileColumn.minimumListingWidth)
        fileColumn.addArrangedSubview(CommanderVerticalScrollArea(tableView, viewport: fileViewport))
        columns.addArrangedSubview(treeColumn)
        let divider = UIView(); divider.backgroundColor = theme.columnBorder
        treeDivider = divider
        divider.widthAnchor.constraint(equalToConstant: 6).isActive = true
        divider.accessibilityIdentifier = "OnlineTreeDivider-\(paneTitle)"
        divider.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(resizeOnlineTree(_:))))
        columns.addArrangedSubview(divider); columns.addArrangedSubview(fileColumn)
        let saved = UserDefaults.commander.double(forKey: "tree_fraction_\(paneTitle)")
        treeFraction = saved > 0 ? CGFloat(min(0.55, max(0.15, saved))) : 0.28
        resizingColumns = columns; resizingTree = treeColumn
        treeWidthConstraint = treeColumn.widthAnchor.constraint(equalTo: columns.widthAnchor, multiplier: treeFraction)
        treeWidthConstraint?.isActive = true
        shell.addArrangedSubview(columns)
        updateNavigation()
    }
    @objc private func resizeOnlineTree(_ gesture: UIPanGestureRecognizer) {
        guard let columns = resizingColumns, let tree = resizingTree, columns.bounds.width > 0 else { return }
        treeFraction = min(0.55, max(0.15, treeFraction + gesture.translation(in: columns).x / columns.bounds.width))
        gesture.setTranslation(.zero, in: columns)
        treeWidthConstraint?.isActive = false
        treeWidthConstraint = tree.widthAnchor.constraint(equalTo: columns.widthAnchor, multiplier: treeFraction)
        treeWidthConstraint?.isActive = true
        if gesture.state == .ended { UserDefaults.commander.set(Double(treeFraction), forKey: "tree_fraction_\(paneTitle)") }
    }
    private func scheduleListingRefresh(after delay: TimeInterval, action: (() -> Void)? = nil) {
        listingRetry?.cancel()
        let expected = readEpoch
        let retry = DispatchWorkItem { [weak self] in
            guard let self, self.readEpoch == expected, self.viewIfLoaded?.window != nil else { return }
            if self.busy || (self.commander?.operationInProgress == true && self.commander?.allowsOperationNavigation != true) || self.presentedViewController != nil {
                self.scheduleListingRefresh(after: 1, action: action); return
            }
            if let action { action() }
            else { self.reload() }
        }
        listingRetry = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.1, delay), execute: retry)
    }
    private func scheduleAutomaticListingRetry(after delay: TimeInterval, action: (() -> Void)? = nil) -> String {
        guard let delay = listingRetryBudget.nextDelay(providerDelay: delay) else { return "" }
        scheduleListingRefresh(after: delay, action: action ?? { [weak self] in self?.reloadListing(automaticRetry: true) })
        let seconds = Int(delay.rounded(.up))
        return "\n" + text("Erneuter Versuch in \(seconds) s", "Retrying in \(seconds) s")
    }
    private var activityStatusKey: String {
        activeActivityKey ?? (nativeExportCount > 0 ? "remote_download_phase" : "directory_loading")
    }
    private func updateNavigation() {
        pathLabel.text = "  " + onlineLocation()
        backButton.isEnabled = canNavigateFolders && !backHistory.isEmpty
        forwardButton.isEnabled = canNavigateFolders && (forwardArchive != nil || !forwardHistory.isEmpty)
        upButton.isEnabled = canNavigateFolders && !folders.isEmpty
        let activity = L10n.get(activityStatusKey)
        let loading = busy || nativeExportCount > 0
        countLabel.text = loading ? activity : "\(selectedIDs.count)/\(visibleItems.count)"
        loadingIndicator.accessibilityLabel = activity
        if loading { loadingIndicator.startAnimating() } else { loadingIndicator.stopAnimating() }
    }
    private func applyListingOrder() {
        let filter = filterField.text ?? ""
        let hidden = UserDefaults.commander.bool(forKey: "show_hidden_files")
        visibleItems = items.filter { OnlineDisplayPolicy.visible($0.name, hidden: hidden) && (filter.isEmpty || $0.name.localizedStandardContains(filter)) }.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            let comparison: ComparisonResult
            switch sortField {
            case 1: comparison = (a.size ?? 0) == (b.size ?? 0) ? a.name.localizedStandardCompare(b.name) : (a.size ?? 0) < (b.size ?? 0) ? .orderedAscending : .orderedDescending
            case 2: comparison = (a.name as NSString).pathExtension.localizedStandardCompare((b.name as NSString).pathExtension)
            case 3: comparison = (a.lastModifiedDateTime ?? "").compare(b.lastModifiedDateTime ?? "")
            default: comparison = a.name.localizedStandardCompare(b.name)
            }
            let order = comparison == .orderedSame ? a.name.localizedStandardCompare(b.name) : comparison
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }
        selectedIDs.formIntersection(Set(visibleItems.map(\.id)))
        filterStatus.isHidden = filter.isEmpty; clearFilterButton.isHidden = filter.isEmpty
        let total = items.filter { OnlineDisplayPolicy.visible($0.name, hidden: hidden) }.count
        filterStatus.text = visibleItems.isEmpty ? L10n.get("filter_no_matches") : String(format: L10n.get("filter_active_status"), visibleItems.count, total)
        if authenticated {
            message.text = visibleItems.isEmpty ? (items.isEmpty ? text("Dieser Ordner ist leer.", "This folder is empty.") : text("Keine passenden Dateien.", "No matching files.")) : nil
        }
        tableView.reloadData(); updateNavigation(); onStateChanged?()
    }
    private func rebuildTree() {
        treeRows = []; var visited = Set<String>()
        func append(_ path: [OneDriveItem]) {
            guard visited.insert(key(path)).inserted else { return }
            treeRows.append(path)
            if expanded.contains(key(path)) {
                for item in (treeChildren[key(path)] ?? []).filter({ $0.isFolder && OnlineDisplayPolicy.visible($0.name, hidden: UserDefaults.commander.bool(forKey: "show_hidden_files")) }) { append(path + [item]) }
            }
        }
        append([])
        treeViewport?.fit(treeRows.map { path in
            String(repeating: "  ", count: path.count) + "▼ " + (path.last?.name ?? locationTitle)
        })
        treeView.reloadData()
    }
    private func resetAccountView() {
        cancelThumbnails()
        stopDropHover()
        thumbnailCache.removeAllObjects()
        listingRetry?.cancel(); readEpoch = UUID()
        listingWarning.isHidden = true; listingWarning.text = nil
        readErrorBox.isHidden = true; retryReadAction = nil
        requiresMicrosoftReconnection = false
        authenticated = false; items = []; folders = []; visibleItems = []
        title = locationTitle
        selectedIDs = []; generation = UUID(); treeChildren = [:]; expanded = ["root"]
        if Self.clipboard?.selection.browser === self { Self.clipboard = nil }
        backHistory = []; forwardHistory = []
        applyListingOrder(); rebuildTree()
    }
    private var requiresMicrosoftReconnection = false

    private var microsoftSignInTitle: String {
        L10n.get(authenticated || requiresMicrosoftReconnection ? "cloud_sign_in_again" : "onedrive_open_online")
    }

    private func showAccountAccessFailure(_ error: Error, bindingChanged: Bool) {
        accessFailureRevision = UUID()
        resetAccountView()
        if isOneDrive {
            requiresMicrosoftReconnection = true
            readSignInButton.setTitle(microsoftSignInTitle, for: .normal)
        }
        if bindingChanged { initialFolderNames = nil }
        readSignInButton.isHidden = bindingChanged || (cloudProfile == nil && !isOneDrive)
        readRetryButton.isHidden = isOneDrive && !bindingChanged
        readRebindButton.isHidden = cloudProfile == nil || !bindingChanged
        readPasswordButton.isHidden = true
        readErrorLabel.text = HistoryFailure.presentation(error)
        readErrorBox.isHidden = false
        message.text = nil
    }
    private func offerMicrosoftSignIn(_ description: String? = nil) {
        message.text = description ?? text("Melde dich bei Microsoft an, um deine OneDrive-Dateien zu öffnen.",
                                           "Sign in to Microsoft to open your OneDrive files.")
        readSignInButton.setTitle(microsoftSignInTitle, for: .normal)
        readErrorLabel.text = nil
        readRetryButton.isHidden = true
        readRebindButton.isHidden = true
        readPasswordButton.isHidden = true
        readSignInButton.isHidden = false
        readErrorBox.isHidden = false
    }
    private func navigate(_ path: [OneDriveItem], history: Int = 0, automaticRetry: Bool = false) {
        guard canNavigateFolders, !automaticRetry || !busy,
              commander?.operationInProgress != true || commander?.allowsOperationNavigation == true else { return }
        if listingWorkID != nil {
            // A user navigation supersedes this pane's listing subscription.
            // The other pane may still be waiting for the same provider read.
            listingWorkID = nil
            readEpoch = UUID()
            work?.cancel()
            busy = false
        }
        if !automaticRetry { onActivate?() }
        run(readOnly: true, folderListing: true, retryRead: { [weak self] in self?.navigate(path, history: history) },
            retryTemporaryListing: true,
            automaticListingRetry: { [weak self] in self?.navigate(path, history: history, automaticRetry: true) }) { [weak self] in
            guard let self else { return }; let old = self.folders
            try await self.load(path: path, automaticRetry: automaticRetry)
            try Task.checkCancellation()
            if self.key(old) != self.key(self.folders) { self.forwardArchive = nil }
            if history == -1 { self.backHistory.removeLast(); self.forwardHistory.append(old) }
            else if history == 1 { self.forwardHistory.removeLast(); self.backHistory.append(old) }
            else if self.key(old) != self.key(path) { self.backHistory.append(old); self.forwardHistory.removeAll() }
        }
    }
    @objc private func openDoubleTappedItem(_ gesture: UITapGestureRecognizer) {
        guard let row = tableView.indexPathForRow(at: gesture.location(in: tableView)), row.row < visibleItems.count else { return }
        let item = visibleItems[row.row]
        if item.isFolder { navigate(folders + [item]) }
        else if !busy { openOnline(item, intent: .open) }
    }
    @objc private func close() {
        if commander?.ownsForegroundOperation(self) != true { cancelPendingWork() }
        if let onClose { onClose() } else { dismiss(animated: true) }
    }
    private var completionNotice: String?
    private var activeActivityKey: String?
    private func observeTransfer(_ client: (any CommanderOnlineClient)?, preparingQueuedTransfer: Bool = false) {
        let progress: (String, Int64, Int64) -> Void = { [weak self] phase, done, total in
            guard let self, total > 0 else { return }
            let activity = self.locationTitle + ": " + L10n.get(phase) + " · \(done)/\(total) Bytes"
            // A read used to prepare a queued transfer can finish before the
            // transfer even starts. Its bytes do not measure the whole job.
            if preparingQueuedTransfer {
                self.commander?.updateTransferProgress(activity, progress: nil)
            } else {
                let percent = Int(min(100, Double(done) / Double(total) * 100))
                self.commander?.updateTransferProgress(activity + " (\(percent)%)", progress: percent)
            }
        }
        (client as? RemoteFileClient)?.transferProgress = progress
        (client as? CloudFileClient)?.transferProgress = progress
        (client as? OneDriveClient)?.transferProgress = progress
    }
    private func stopObservingTransfer(_ client: (any CommanderOnlineClient)?) {
        (client as? RemoteFileClient)?.transferProgress = nil
        (client as? CloudFileClient)?.transferProgress = nil
        (client as? OneDriveClient)?.transferProgress = nil
    }
    private func transferProgress(_ completed: Int, total: Int, name: String) {
        let percent = total == 0 ? 0 : completed * 100 / total
        commander?.updateTransferProgress(locationTitle + ": \(completed)/\(total) " + text("Objekte bearbeitet", "items processed") + " (\(percent)%) · " + name, progress: percent)
    }
    private func rememberRecovery(_ client: any CommanderOnlineClient, source: String) {
        guard let backup = client.moveBackupLocation else { return }
        record(L10n.get("remote_recovery"), source: source, destination: backup)
        completionNotice = L10n.get("remote_recovery_notice") + "\n" + backup
    }
    private func run(transfer: Bool = false, historyAction: String? = nil, progressTitle: String? = nil,
                     activityKey: String? = nil, readOnly: Bool = false, folderListing: Bool = false, retryRead: (() -> Void)? = nil,
                     retryTemporaryListing: Bool = false,
                     automaticListingRetry: (() -> Void)? = nil,
                     queueAdmission: Bool = false, authenticating: Bool = false, scopedMutation: Bool = false,
                     independentDeletionReservation: CommanderLocalReservation? = nil,
                     _ action: @escaping () async throws -> Void) {
        guard !busy, commander?.operationInProgress != true ||
            (readOnly && activityKey == nil && commander?.allowsOperationNavigation == true) else { return }
        guard readOnly || authenticating || scopedMutation ||
            (queueAdmission ? commander?.canAdmitCloudTransfers == true : commander?.allowForegroundCloudMutation() != false) else { return }
        readErrorBox.isHidden = true
        readRetryButton.isHidden = false
        let inlineReadError = readOnly || activityKey == "file_opening"
        retryReadAction = inlineReadError ? retryRead : nil
        busy = true; completionNotice = nil; activeOperationPaths = nil
        let listingID = folderListing ? UUID() : nil
        listingWorkID = listingID
        activeActivityKey = activityKey
        let accessRevision = accessFailureRevision
        let showsProgress = transfer || activityKey != nil
        updateNavigation()
        if showsProgress {
            observeTransfer(client, preparingQueuedTransfer: queueAdmission)
            let title = progressTitle ?? locationTitle + ": " + (activityKey.map { L10n.get($0) } ?? text("Übertragung läuft…", "transferring…"))
            commander?.showProgress(title, progress: 0, cancellable: true, indeterminate: true,
                navigationOwner: self, independentDeletionReservation: independentDeletionReservation,
                onCancel: { [weak self] in self?.work?.cancel() })
        }
        work = Task { [weak self] in
            guard let self, self.listingWorkID == listingID else { return }
            var status = self.locationTitle + ": " + self.text("fertig", "complete")
            var failureNotice: String?
            defer {
                if self.listingWorkID == listingID {
                    let detachedOwner = showsProgress && self.commander?.ownsForegroundOperation(self) == true && self.viewIfLoaded?.window == nil
                    self.listingWorkID = nil
                    self.busy = false; self.activeActivityKey = nil
                    self.refreshControl?.endRefreshing(); self.updateNavigation()
                    if showsProgress { self.commander?.finishProgress(status); self.stopObservingTransfer(self.client) }
                    if transfer { self.commander?.refreshAllPanes(clearSelectionIn: []) }
                    self.onStateChanged?()
                    self.activeOperationPaths = nil
                    self.offerUploadRecovery()
                    if detachedOwner, let failureNotice, let commander = self.commander {
                        commander.enqueueOperationNotice(title: self.locationTitle, message: failureNotice)
                    }
                }
            }
            do { try await action(); status = self.completionNotice ?? status }
            catch is CancellationError {
                status = self.text("Abgebrochen; abgeschlossene Schritte bleiben erhalten.", "Cancelled; completed steps are retained.") + (self.completionNotice.map { "\n" + $0 } ?? "")
                if let historyAction { self.record(L10n.get(historyAction), source: self.activeOperationPaths?.source ?? self.onlineLocation(), destination: self.activeOperationPaths?.destination ?? self.onlineLocation(), error: CancellationError()) }
            }
            catch where Task.isCancelled {
                status = self.text("Abgebrochen; abgeschlossene Schritte bleiben erhalten.", "Cancelled; completed steps are retained.")
                    + (self.completionNotice.map { "\n" + $0 } ?? "")
                if let historyAction { self.record(L10n.get(historyAction), source: self.activeOperationPaths?.source ?? self.onlineLocation(), destination: self.activeOperationPaths?.destination ?? self.onlineLocation(), error: CancellationError()) }
            }
            catch {
                guard self.listingWorkID == listingID else { return }
                let description = HistoryFailure.presentation(error)
                status = description + (self.completionNotice.map { "\n" + $0 } ?? "")
                failureNotice = status
                let issue = error as NSError
                let accountAction = HistoryFailure(error).accountAction
                if let historyAction { self.record(L10n.get(historyAction), source: self.activeOperationPaths?.source ?? self.onlineLocation(), destination: self.activeOperationPaths?.destination ?? self.onlineLocation(), error: error) }
                guard self.accessFailureRevision == accessRevision else { return }
                if let accountAction, let clientID = self.client?.clientID {
                    NotificationCenter.default.post(name: OneDriveClient.listingChanged, object: clientID,
                        userInfo: ["accessError": error, "bindingChanged": accountAction == .rebind])
                } else if inlineReadError {
                    self.readSignInButton.isHidden = true
                    self.readPasswordButton.isHidden = self.remoteProfile?.usesPassword != true ||
                        issue.domain != "OpenCommander.Remote" ||
                        !["remote_password_missing", "remote_auth_failed", "remote_keychain_failed"].contains(issue.localizedDescription)
                    if issue.domain == "OpenCommander.Remote",
                       ["remote_host_key_changed", "remote_host_key_unverified"].contains(issue.localizedDescription) {
                        self.authenticated = false
                        self.items.removeAll()
                        self.treeChildren.removeAll()
                        self.selectedIDs.removeAll()
                        self.applyListingOrder()
                        self.rebuildTree()
                    }
                    self.readRebindButton.isHidden = true
                    var retryNotice = ""
                    if retryTemporaryListing {
                        let delay = (error as? OneDriveFailure)?.listingRetryAfter ?? CloudProviderErrors.cooldown(error, minimum: 0)
                        if let delay {
                            retryNotice = self.scheduleAutomaticListingRetry(after: delay, action: automaticListingRetry)
                        }
                    }
                    self.readErrorLabel.text = description + (self.items.isEmpty ? "" : "\n" + L10n.get("online_read_failed_retained")) + retryNotice
                    self.readErrorBox.isHidden = false
                    self.message.text = nil
                } else { self.error(status) }
            }
        }
    }
    private func error(_ description: String) {
        message.text = items.isEmpty ? description : nil
        guard presentedViewController == nil, view.window != nil else { return }
        let alert = UIAlertController(title: locationTitle, message: description, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
    private func load(path: [OneDriveItem]? = nil, automaticRetry: Bool = false) async throws {
        guard let client else { return }
        if !automaticRetry { listingRetryBudget = DirectoryListingRetry() }
        cancelThumbnails()
        let thumbnailGeneration = UUID()
        thumbnailListing = thumbnailGeneration
        defer {
            if thumbnailListing == thumbnailGeneration {
                thumbnailListing = nil
                requestVisibleThumbnails()
            }
        }
        readEpoch = UUID(); listingRetry?.cancel()
        let expected = readEpoch
        var requested = path ?? folders
        var restoredAncestors: [String: [OneDriveItem]] = [:]
        let restoringSavedPath = path == nil ? initialFolderNames : nil
        if let names = restoringSavedPath {
            requested = []
            for name in names {
                try Task.checkCancellation()
                do {
                    let resolved = try await client.savedFolder(named: name, under: requested.last?.id)
                    guard readEpoch == expected else { throw CancellationError() }
                    restoredAncestors[key(requested)] = resolved.siblings
                    requested.append(resolved.folder)
                } catch let failure as NSError where failure.domain == "OpenCommander.Cloud" && failure.localizedDescription == "cloud_saved_folder_missing" {
                    guard readEpoch == expected else { throw CancellationError() }
                    initialFolderNames = nil
                    throw failure
                }
            }
        }
        let response = try await client.browserListing(of: requested.last?.id)
#if DEBUG
        try await holdListingAcceptanceIfRequested(expected: expected)
#endif
        try Task.checkCancellation()
        guard readEpoch == expected else { throw CancellationError() }
        let listing = response.items
        var cache = treeChildren.merging(restoredAncestors) { _, fresh in fresh }
        // Mutation invalidation must not leave a nested location with only
        // an empty root row. Rebuild its ancestor listings, not the whole drive.
        for count in 0..<requested.count {
            let ancestor = Array(requested.prefix(count))
            if cache[key(ancestor)] == nil {
                cache[key(ancestor)] = try await client.freshNavigationChildren(of: ancestor.last?.id)
                guard readEpoch == expected else { throw CancellationError() }
            }
        }
        try Task.checkCancellation()
        guard readEpoch == expected else { throw CancellationError() }
        if restoringSavedPath != nil { initialFolderNames = nil }
        let sameFolder = requested.map(\.id) == folders.map(\.id)
        let departed = !folders.isEmpty && requested.map(\.id) == folders.dropLast().map(\.id) ? folders.last?.id : nil
        items = listing
        folders = requested
        onNavigationSaved?(requested.map(\.name))
        selectedIDs = sameFolder ? selectedIDs.intersection(Set(listing.map(\.id))) : Set([departed].compactMap { $0 }.filter { id in listing.contains { $0.id == id } })
        cache[key(folders)] = listing; treeChildren = cache
        for count in 0...folders.count { expanded.insert(key(Array(folders.prefix(count)))) }
        authenticated = true
        title = folders.last?.name ?? locationTitle
        if let cachedAt = response.cachedAt {
            let stamp = DateFormatter.localizedString(from: cachedAt, dateStyle: .none, timeStyle: .medium)
            listingWarning.text = text("Zwischengespeicherter Stand von \(stamp). ", "Cached listing from \(stamp). ")
                + (response.displayWarning ?? "")
                + scheduleAutomaticListingRetry(after: response.retryAfter ?? 10)
            listingWarning.isHidden = false
        } else {
            listingWarning.text = response.displayWarning
            listingWarning.isHidden = listingWarning.text == nil
        }
        applyListingOrder(); rebuildTree()
    }
#if DEBUG
    /// Only the separate native acceptance bundle can delay an actual provider
    /// response. Deliberately do not propagate cancellation into the hold: the
    /// test must release a late reply AFTER the user has navigated elsewhere.
    private func holdListingAcceptanceIfRequested(expected: UUID) async throws {
        guard CommanderRuntimeHooks.isMacUITestHost,
              let root = AppDelegate.macUITestRoot else { return }
        let paneFlag = root.appendingPathComponent("HoldCloudListing-\(paneTitle).txt")
        let isPaneHold = FileManager.default.fileExists(atPath: paneFlag.path)
        let suffix = isPaneHold ? "-\(paneTitle)" : ""
        let flag = isPaneHold ? paneFlag : root.appendingPathComponent("HoldCloudListing.txt")
        guard let data = try? Data(contentsOf: flag), data.count <= 64,
              let value = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let nonce = UUID(uuidString: value) else { return }
        try Data(nonce.uuidString.utf8).write(to: root.appendingPathComponent("CloudListingReady\(suffix).txt"), options: .atomic)
        let released = await Task.detached(priority: .utility) {
            let deadline = Date().addingTimeInterval(90)
            while FileManager.default.fileExists(atPath: flag.path), Date() < deadline {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            return !FileManager.default.fileExists(atPath: flag.path)
        }.value
        let diagnostic = "\(nonce.uuidString) released=\(released) cancelled=\(Task.isCancelled) stale=\(readEpoch != expected)"
        try Data(diagnostic.utf8).write(to: root.appendingPathComponent("CloudListingReleased\(suffix).txt"), options: .atomic)
        guard released else { throw CancellationError() }
    }
#endif
    @objc private func reload() {
        reloadListing(automaticRetry: false)
    }
    private func reloadListing(automaticRetry: Bool) {
        guard client != nil else { refreshControl?.endRefreshing(); return }
        recoveryOffered = false
        run(readOnly: true, folderListing: true, retryTemporaryListing: true) { [weak self] in
            try await self?.load(automaticRetry: automaticRetry)
        }
    }
    private func promptForServerPassword() {
        guard !busy, let profile = remoteProfile, profile.usesPassword else { return }
        onActivate?()
        let prompt = UIAlertController(title: L10n.get("remote_password_prompt"), message: profile.displayAddress, preferredStyle: .alert)
        prompt.addTextField { field in
            field.isSecureTextEntry = true
            field.accessibilityIdentifier = "ServerSessionPassword"
        }
        prompt.addAction(UIAlertAction(title: L10n.get("remote_password_session"), style: .default) { [weak self, weak prompt] _ in
            guard let self, let password = prompt?.textFields?.first?.text else { return }
            do {
                try RemotePasswordStore.shared.setSessionPassword(password, for: profile)
                self.reload()
            } catch {
                self.readErrorLabel.text = HistoryFailure.presentation(error)
            }
        })
        prompt.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        present(prompt, animated: true)
    }
    @objc private func actions() {
        onActivate?()
        guard !busy else { return }
        let menu = UIAlertController(title: locationTitle, message: text("Dateien und Ordner direkt in OpenCommander. Vorschau, Kopieren, Verschieben und Drag-and-drop verwenden die normalen Bedienelemente.", "Files and folders directly in OpenCommander. Preview, copy, move and drag-and-drop use the regular controls."), preferredStyle: .actionSheet)
        if commander?.operationInProgress == true {
            menu.addAction(UIAlertAction(title: L10n.get("refresh"), style: .default) { [weak self] _ in self?.reload() })
            menu.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
            if let popover = menu.popoverPresentationController {
                popover.sourceView = actionButton; popover.sourceRect = actionButton.bounds
            }
            present(menu, animated: true)
            return
        }
        if isOneDrive {
            menu.addAction(UIAlertAction(title: microsoftSignInTitle, style: .default) { [weak self] _ in self?.connect() })
            menu.addAction(UIAlertAction(title: text("Microsoft-App einrichten", "Configure Microsoft app"), style: .default) { [weak self] _ in self?.configure() })
        } else if let cloudProfile {
            menu.addAction(UIAlertAction(title: L10n.get("cloud_repair_connection"), style: .default) { [weak self] _ in
                self?.commander?.showCloudRepairActions(cloudProfile)
            })
        }
        if client != nil && authenticated {
            if !folders.isEmpty { menu.addAction(UIAlertAction(title: text("Übergeordneter Ordner", "Parent folder"), style: .default) { [weak self] _ in
                self?.navigateOnlineParent()
            }) }
            menu.addAction(UIAlertAction(title: text("Aktualisieren", "Refresh"), style: .default) { [weak self] _ in self?.reload() })
            menu.addAction(UIAlertAction(title: text("Neuer Ordner", "New folder"), style: .default) { [weak self] _ in self?.namePrompt(item: nil) })
            menu.addAction(UIAlertAction(title: text("Dateien / Ordner hochladen…", "Upload files / folders…"), style: .default) { [weak self] _ in
                guard let self else { return }
                let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item, .folder], asCopy: false)
                picker.delegate = self; picker.allowsMultipleSelection = true
                self.present(picker, animated: true)
            })
            menu.addAction(UIAlertAction(title: text("Verbindung trennen", "Disconnect"), style: .destructive) { [weak self] _ in
                if self?.isOneDrive == false { self?.onClose?() } else { self?.disconnect() }
            })
        }
        menu.addAction(UIAlertAction(title: text("Abbrechen", "Cancel"), style: .cancel))
        if let item = selectedItems.first, let row = visibleItems.firstIndex(where: { $0.id == item.id }) {
            menu.addAction(UIAlertAction(title: text("Ausgewählte Datei / Ordner…", "Selected file / folder…"), style: .default) { [weak self] _ in self?.itemActions(item, row: IndexPath(row: row, section: 0)) })
        }
        menu.popoverPresentationController?.sourceView = actionButton
        menu.popoverPresentationController?.sourceRect = actionButton.bounds
        present(menu, animated: true)
    }
    private func configure() {
        let alert = UIAlertController(title: text("Microsoft-App-Registrierung", "Microsoft app registration"),
            message: text("Einmalige Entwickler-Einrichtung:\n\n1. Auf entra.microsoft.com → App-Registrierungen → Neue Registrierung: OpenCommander, auch persönliche Microsoft-Konten zulassen.\n2. Authentifizierung → Öffentliche Clientflows zulassen: Ja.\n3. API-Berechtigungen → Microsoft Graph → Delegiert: Files.ReadWrite.\n4. Application (client) ID hier einfügen. Kein Client-Secret und kein Passwort.\n\nDetails: docs/onedrive-online.md im Repository.",
                "One-time developer setup:\n\n1. entra.microsoft.com → App registrations → New registration: OpenCommander, allow personal Microsoft accounts too.\n2. Authentication → Allow public client flows: Yes.\n3. API permissions → Microsoft Graph → Delegated: Files.ReadWrite.\n4. Paste Application (client) ID below. No client secret or password.\n\nDetails: docs/onedrive-online.md in the repository."), preferredStyle: .alert)
        alert.addTextField { [weak self] field in
            field.placeholder = "Application (client) ID"; field.autocorrectionType = .no
            field.text = self?.client?.clientID
            field.accessibilityIdentifier = "OneDriveClientID"
        }
        alert.addAction(UIAlertAction(title: text("Speichern", "Save"), style: .default) { [weak self] _ in
            guard let self else { return }
            let id = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard OneDriveClient.validClientID(id) else { self.error(self.text("Die Client-ID muss eine gültige UUID sein.", "Client ID must be a valid UUID.")); return }
            self.client = OneDriveClient.browserClient(clientID: id)
            self.installListingObserver()
            UserDefaults.commander.set(id, forKey: self.clientIDKey)
            self.resetAccountView()
            self.connect()
        })
        alert.addAction(UIAlertAction(title: text("Anleitung öffnen", "Open instructions"), style: .default) { _ in
            DesktopBridge.shared?.openFile(URL(string: "https://learn.microsoft.com/en-us/entra/identity-platform/quickstart-register-app")!, application: nil) { _, _ in }
        })
        alert.addAction(UIAlertAction(title: text("Abbrechen", "Cancel"), style: .cancel))
        present(alert, animated: true)
    }
    func connect() {
        guard isOneDrive else { return }
        onActivate?()
        guard !busy, commander?.operationInProgress != true,
              client.map({ commander?.canChangeOnlineAccount(for: $0.clientID) != false }) != false else {
            error(L10n.get("transfer_paths_busy"))
            return
        }
        guard let client else { configure(); return }
        // Authentication restores access to paused jobs. Their saved account
        // binding is still checked when they acquire a worker.
        run(authenticating: true) { [weak self] in
            guard let self else { return }
            self.signingIn = true
            defer {
                self.signingIn = false
                self.microsoftBrowserAttempt = nil
                self.signInControls.isHidden = true
                if !self.authenticated { self.offerMicrosoftSignIn(OneDriveFailure.signInRequired.localizedDescription) }
            }
            let code = try await client.beginLogin()
            let attemptID = UUID()
            self.microsoftBrowserAttempt = code.verificationURL.map { (id: attemptID, url: $0, code: code.user_code) }
            let alert = UIAlertController(title: self.text("Microsoft-Anmeldung", "Microsoft sign-in"),
                message: self.text("Dein Microsoft-Gerätecode:\n\n\(code.user_code)\n\nDie Taste unten kopiert den Code und öffnet Microsoft. Füge den Code dort mit ⌘V ein und wähle Weiter.",
                    "Your Microsoft device code:\n\n\(code.user_code)\n\nThe button below copies the code and opens Microsoft. Paste the code there with ⌘V and select Next."), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: self.text("Code kopieren und Browser öffnen", "Copy code and open browser"), style: .default) { [weak self] _ in
                guard let self, self.microsoftBrowserAttempt?.id == attemptID else { return }
                self.signInControls.isHidden = false
                self.openMicrosoftBrowser()
            })
            alert.addAction(UIAlertAction(title: self.text("Abbrechen", "Cancel"), style: .cancel) { [weak self] _ in self?.work?.cancel() })
            self.present(alert, animated: true)
            self.message.text = self.text("Warte auf Microsoft-Anmeldung…", "Waiting for Microsoft sign-in…")
            do {
                try await client.completeLogin(code)
                self.microsoftBrowserAttempt = nil
                self.signInControls.isHidden = true
                if self.presentedViewController === alert { await self.dismissAsync() }
                try await self.load()
            } catch {
                if self.presentedViewController === alert { await self.dismissAsync() }
                if Task.isCancelled { self.message.text = L10n.get("history_error_cancelled") }
                throw error
            }
        }
    }
    private func openMicrosoftBrowser() {
        guard let attempt = microsoftBrowserAttempt, signingIn else { return }
        UIPasteboard.general.string = attempt.code
        guard let bridge = DesktopBridge.shared else { message.text = L10n.get("cloud_setup_browser_failed"); return }
        bridge.openFile(attempt.url, application: nil) { [weak self] opened, _ in
            guard let self, self.signingIn, self.microsoftBrowserAttempt?.id == attempt.id else { return }
            self.message.text = L10n.get(opened ? "cloud_setup_browser_wait" : "cloud_setup_browser_failed")
        }
    }
    private func dismissAsync() async {
        await withCheckedContinuation { continuation in dismiss(animated: true) { continuation.resume() } }
    }
    private func disconnect() {
        let alert = UIAlertController(title: text("OneDrive trennen?", "Disconnect OneDrive?"), message: text("Die gespeicherte Anmeldung wird aus dem Schlüsselbund entfernt. Online-Dateien werden nicht gelöscht.", "The saved sign-in is removed from Keychain. Online files are not deleted."), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: text("Trennen", "Disconnect"), style: .destructive) { [weak self] _ in
            guard let self else { return }
            do {
                try self.client?.disconnect(); self.resetAccountView()
                self.offerMicrosoftSignIn(self.text("Verbindung getrennt.", "Disconnected."))
            } catch { self.error(HistoryFailure.presentation(error)) }
        })
        alert.addAction(UIAlertAction(title: text("Abbrechen", "Cancel"), style: .cancel))
        present(alert, animated: true)
    }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { tableView === treeView ? treeRows.count : visibleItems.count }
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = OneDriveCell(style: .default, reuseIdentifier: nil)
        let theme = palette
        if tableView === treeView {
            let path = treeRows[indexPath.row], id = key(path)
            cell.activateEntry = { [weak self, weak tableView] in
                guard let self, let tableView, let row = self.treeRows.firstIndex(where: { self.key($0) == id }) else { return }
                self.tableView(tableView, didSelectRowAt: IndexPath(row: row, section: 0))
            }
            cell.textLabel?.text = String(repeating: "  ", count: path.count) + (expanded.contains(id) ? "▼ " : "▶ ") + (path.last?.name ?? locationTitle)
            cell.textLabel?.font = .systemFont(ofSize: 12); cell.textLabel?.textColor = theme.primaryText
            cell.backgroundColor = id == key(folders) ? theme.selectionBackground : .clear
            cell.accessibilityIdentifier = "OneDriveTree-\(id)"
            return cell
        }
        let item = visibleItems[indexPath.row]
        cell.activateEntry = { [weak self, weak tableView] in
            guard let self, let tableView, let row = self.visibleItems.firstIndex(where: { $0.id == item.id }) else { return }
            (tableView as? CommanderSelectionTableView)?.resetSelectionModifiers()
            self.tableView(tableView, didSelectRowAt: IndexPath(row: row, section: 0))
        }
        let row = UIStackView(); row.spacing = 4; row.alignment = .center; row.translatesAutoresizingMaskIntoConstraints = false
        let archive = !item.isFolder && CommanderNativeArchive.supports(item.name)
        let icon = UIImageView(image: UIImage(systemName: item.isFolder ? "folder.fill" : (archive ? "archivebox.fill" : "doc")))
        icon.contentMode = .scaleAspectFit
        icon.tintColor = item.isFolder ? .systemOrange : (archive ? .systemPurple : .systemBlue)
        icon.widthAnchor.constraint(equalToConstant: 24).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 24).isActive = true
        cell.thumbnailIcon = icon
        row.addArrangedSubview(icon)
        cell.contentView.addSubview(row)
        let fileType = item.isFolder ? "DIR" : CommanderNativeArchive.typeLabel(item.name)
        for field in CommanderFileColumn.visible {
            let index = field.rawValue
            let value: String
            switch field {
            case .name: value = item.name
            case .size: value = item.isFolder ? "DIR" : item.size.map { L10n.fileSize($0) } ?? "—"
            case .type: value = fileType
            case .date: value = OnlineDisplayPolicy.modifiedDate(item.lastModifiedDateTime)
            case .path: value = onlineLocation(item.name)
            case .owner, .group: value = "—"
            }
            let label = UILabel(); label.text = value; label.font = .systemFont(ofSize: index == 0 ? 12 : 10)
            label.textColor = index == 0 ? theme.primaryText : theme.secondaryText
            row.addArrangedSubview(label)
            if field != .name {
                let column = field
                if field == .path { label.lineBreakMode = .byTruncatingMiddle }
                column.constrainWidth(of: label, in: cell.contentView)
                label.textAlignment = .center
                if column == .type { label.numberOfLines = 2 }
                row.setCustomSpacing(0, after: label)
            }
            else { label.lineBreakMode = .byTruncatingMiddle; label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        }
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor), row.centerYAnchor.constraint(equalTo: cell.contentView.centerYAnchor)])
        cell.backgroundColor = selectedIDs.contains(item.id) ? theme.selectionBackground : theme.fileBackground
        cell.isAccessibilityElement = true; cell.accessibilityLabel = item.name
        cell.accessibilityValue = fileType.replacingOccurrences(of: "\n", with: ", ")
        cell.accessibilityIdentifier = "OneDriveFile-\(item.id)"
        cell.accessibilityTraits = selectedIDs.contains(item.id) ? [.button, .selected] : [.button]
        return cell
    }
    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        guard tableView === self.tableView, let cell = cell as? OneDriveCell else { return }
        requestThumbnail(for: cell, at: indexPath)
    }
    func tableView(_ tableView: UITableView, didEndDisplaying cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        guard tableView === self.tableView, let cell = cell as? OneDriveCell,
              let id = cell.thumbnailRequest else { return }
        thumbnailRequests.remove(id)
        cell.thumbnailRequest = nil
        ThumbnailWorkQueue.online.cancel(id)
    }
    private func cancelThumbnails() {
        thumbnailListing = nil
        for id in thumbnailRequests { ThumbnailWorkQueue.online.cancel(id) }
        thumbnailRequests.removeAll()
        for cell in tableView.visibleCells.compactMap({ $0 as? OneDriveCell }) {
            cell.thumbnailRequest = nil
        }
    }
    private func requestVisibleThumbnails() {
        for index in tableView.indexPathsForVisibleRows ?? [] {
            if let cell = tableView.cellForRow(at: index) as? OneDriveCell { requestThumbnail(for: cell, at: index) }
        }
    }
    private func requestThumbnail(for cell: OneDriveCell, at index: IndexPath) {
        guard thumbnailsEnabled, thumbnailListing == nil, view.window != nil,
              let client, cell.thumbnailRequest == nil, visibleItems.indices.contains(index.row) else { return }
        let item = visibleItems[index.row]
        let ext = (item.name as NSString).pathExtension.lowercased()
        guard cell.accessibilityIdentifier == "OneDriveFile-\(item.id)",
              !item.isFolder, item.remoteItem == nil, item.deleted == nil,
              let size = item.size, size > 0, ThumbnailInputPolicy.permits(size: size),
              UTType(filenameExtension: ext)?.conforms(to: .image) == true else { return }
        let version = item.thumbnailCacheVersion
        let cacheKey = version.map { version in
            [item.id, item.name, version, String(size)].map { "\($0.utf8.count):\($0)" }.joined() as NSString
        }
        if let cacheKey, let image = thumbnailCache.object(forKey: cacheKey) {
            cell.thumbnailIcon?.image = image
#if DEBUG
            traceThumbnail("cached")
            if thumbnailStressFixture { cell.accessibilityValue = "Thumbnail cached" }
#endif
            return
        }
        let id = UUID()
        cell.thumbnailRequest = id
        thumbnailRequests.insert(id)
        ThumbnailWorkQueue.online.enqueue(id, configuration: cloudProfile?.configPath) { [weak self, weak cell] in
            defer {
                self?.thumbnailRequests.remove(id)
                if cell?.thumbnailRequest == id { cell?.thumbnailRequest = nil }
            }
            guard self?.thumbnailRequests.contains(id) == true, cell?.thumbnailRequest == id else { return }
            do {
#if DEBUG
                self?.traceThumbnail("start")
#endif
                // A backend using rclone serializes requests through its
                // configuration lease. Allow for that wait plus the verified
                // metadata reads before and after the thumbnail download.
                let usesRclone = self?.cloudProfile != nil
                let limits = OnlinePreviewLimits(maximumBytes: ThumbnailInputPolicy.maximumBytes,
                                                 timeout: usesRclone ? 30 : 15, stallTimeout: usesRclone ? 10 : 5,
                                                 isThumbnail: true)
                let url = try await client.downloadPreview(item, limits: limits)
                defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                try Task.checkCancellation()
                let image = try await ImagePreviewLoader.loadThumbnail(at: url)
                guard !Task.isCancelled, let self, let cell, self.thumbnailRequests.contains(id),
                      cell.thumbnailRequest == id else { return }
                let thumbnail = UIImage(cgImage: image)
                if let cacheKey { self.thumbnailCache.setObject(thumbnail, forKey: cacheKey, cost: image.bytesPerRow * image.height) }
                cell.thumbnailIcon?.image = thumbnail
#if DEBUG
                self.traceThumbnail("rendered")
                if self.thumbnailStressFixture { cell.accessibilityValue = "Thumbnail rendered" }
#endif
            } catch {
                // Keep the file-type icon when a thumbnail cannot be read.
#if DEBUG
                let reason: String
                if Task.isCancelled || error is CancellationError { reason = "cancelled" }
                else if case .message(let text) = error as? OneDriveFailure, text == L10n.get("preview_timeout") { reason = "timeout" }
                else {
                    let value = error as NSError
                    reason = value.domain == "OpenCommander.Remote" && value.localizedDescription == "remote_changed" ? "version-refused" : "failed"
                }
                self?.traceThumbnail(reason)
#endif
            }
        }
    }
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        commander?.view.endEditing(true)
        tableView.deselectRow(at: indexPath, animated: false)
        onActivate?()
        if tableView === treeView {
            guard canNavigateFolders else { return }
            let path = treeRows[indexPath.row], id = key(path)
            if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
            if id == key(folders) { rebuildTree() } else { navigate(path) }
        } else {
            guard !busy else { return }
            guard visibleItems.indices.contains(indexPath.row) else { return }
            let item = visibleItems[indexPath.row]
            let modifiers = (tableView as? CommanderSelectionTableView)?.consumeSelectionModifiers() ?? []
            let selection = DesktopInteractionPolicy.selection(clicked: item.id, visible: visibleItems.map(\.id), selected: selectedIDs,
                anchor: selectionAnchor, extend: modifiers.contains(.shift), toggle: modifiers.contains(.command))
            selectedIDs = selection.keys; selectionAnchor = selection.anchor
            updateFileSelectionAppearance()
            updateNavigation(); onActivate?()
        }
    }
    private func updateFileSelectionAppearance() {
        // Selection styling must not replace thumbnails or potential drag-source cells.
        for cell in tableView.visibleCells {
            guard let index = tableView.indexPath(for: cell), visibleItems.indices.contains(index.row) else { continue }
            let selected = selectedIDs.contains(visibleItems[index.row].id)
            cell.backgroundColor = selected ? commander?.theme.selectionBackground : commander?.theme.fileBackground
            cell.accessibilityTraits = selected ? [.button, .selected] : [.button]
        }
    }
    private func itemActions(_ item: OneDriveItem, row: IndexPath) {
        let alert = UIAlertController(title: item.name, message: nil, preferredStyle: .actionSheet)
        selectedIDs = [item.id]; tableView.reloadData(); updateNavigation(); onActivate?()
        if !item.isFolder {
            alert.addAction(UIAlertAction(title: L10n.get("preview"), style: .default) { [weak self] _ in self?.openOnline(item, intent: .preview) })
            alert.addAction(UIAlertAction(title: L10n.get("open"), style: .default) { [weak self] _ in self?.openOnline(item, intent: .open) })
            alert.addAction(UIAlertAction(title: L10n.get("open_with"), style: .default) { [weak self] _ in self?.openOnline(item, intent: .chooseApplication) })
            alert.addAction(UIAlertAction(title: text("Herunterladen…", "Download…"), style: .default) { [weak self] _ in
                self?.run(activityKey: "file_opening") { [weak self] in
                    guard let self, let client = self.client else { return }
                    let url = try await client.download(item)
                    try await self.exportDownloadedFile(url)
                }
            })
        }
        alert.addAction(UIAlertAction(title: L10n.get("copy"), style: .default) { [weak self] _ in self?.copyOnlineSelection(move: false) })
        alert.addAction(UIAlertAction(title: L10n.get("cut"), style: .default) { [weak self] _ in self?.copyOnlineSelection(move: true) })
        alert.addAction(UIAlertAction(title: text("Umbenennen", "Rename"), style: .default) { [weak self] _ in self?.namePrompt(item: item) })
        alert.addAction(UIAlertAction(title: deleteTitle, style: .destructive) { [weak self] _ in self?.confirmRecycle(item) })
        alert.addAction(UIAlertAction(title: text("Abbrechen", "Cancel"), style: .cancel))
        alert.popoverPresentationController?.sourceView = tableView
        alert.popoverPresentationController?.sourceRect = tableView.rectForRow(at: row)
        present(alert, animated: true)
    }
    private func namePrompt(item: OneDriveItem?) {
        let alert = UIAlertController(title: item == nil ? text("Neuer Ordner", "New folder") : text("Umbenennen", "Rename"), message: nil, preferredStyle: .alert)
        alert.addTextField { $0.text = item?.name }
        alert.addAction(UIAlertAction(title: text("Speichern", "Save"), style: .default) { [weak self] _ in
            let name = alert.textFields?.first?.text ?? ""
            let googleFolder = (self?.client as? CloudFileClient)?.profile.kind == "drive" && item?.isFolder == true
            let queuedRename = (self?.client is OneDriveClient || googleFolder) && self?.commander?.canAdmitCloudTransfers == true &&
                item.map { $0.remoteItem == nil && $0.deleted == nil && $0.root == nil && ($0.isFolder ? $0.file == nil : $0.file != nil) } == true
            self?.run(transfer: queuedRename, historyAction: item == nil ? "folder" : "rename_button", queueAdmission: queuedRename, scopedMutation: item == nil && self?.remoteProfile == nil) { [weak self] in
                guard let self, let client = self.client else { return }
                if let item {
                    if let cloud = client as? CloudFileClient, cloud.profile.kind == "drive",
                       item.isFolder || cloud.isGoogleNativeDocument(item) {
                        guard name != item.name else { return }
                        if item.isFolder && queuedRename {
                            guard let commander = self.commander else { throw CancellationError() }
                            let intent = try await cloud.prepareGoogleNativeRelocation(item, to: name, parentPath: nil, expectedParentID: nil)
                            let job = try PendingCrossCloudMove.prepareGoogleRelocation(intent,
                                sourceLocation: self.onlineLocation(item.name), destinationLocation: self.onlineLocation(name))
                            try await commander.admitCloudCheckpoint(.crossMove(job))
                            self.completionNotice = L10n.get("transfer_queued")
                            return
                        }
                        let undo = try await cloud.renameGoogleNativeDocument(item, to: name)
                        self.record(L10n.get("rename_button"), source: self.onlineLocation(item.name), destination: self.onlineLocation(name), undo: undo)
                        try await self.load()
                        return
                    }
                    if queuedRename {
                        guard name != item.name else { return }
                        guard client.validFileName(name) else { throw OneDriveFailure.message("Invalid OneDrive name.") }
                        guard let commander = self.commander else { throw CancellationError() }
                        let parent = try await client.metadata(item.id).parentReference?.id
                        let job = try await PendingCrossCloudMove.prepare(item, source: client, target: client,
                            parent: parent, name: name, sourceLocation: self.onlineLocation(item.name), destinationLocation: self.onlineLocation(name))
                        try await commander.admitCloudCheckpoint(.crossMove(job))
                        self.completionNotice = L10n.get("transfer_queued")
                        return
                    }
                    let account = try await client.accountIdentity()
                    let content = try await CommanderOnlineTools.contentSnapshot(client, item: item)
                    let parent = try await client.metadata(item.id).parentReference?.id
                    let parentPath = try client.persistentPath(parent)
                    try await client.rename(item, to: name)
                    let undo = try PersistentOnlineUndo.relocation(client, current: await client.metadata(item.id), content: content,
                        parent: parent, parentPath: parentPath, name: item.name, account: account)
                    self.record(L10n.get("rename_button"), source: self.onlineLocation(item.name), destination: self.onlineLocation(name), undo: undo)
                }
                else {
                    let account = try await client.accountIdentity(), parent = self.folders.last?.id
                    guard let commander = self.commander else { throw CancellationError() }
                    try await commander.withOnlineCreation(client: client, parent: parent, name: name) {
                        let undo: CloudUndoPayload?
                        if let native = client as? OneDriveClient {
                            undo = try await PersistentOnlineUndo.createNativeFolder(name, parent: parent, client: native, account: account)
                            let created = L10n.get("folder_created", name)
                            self.completionNotice = undo == nil ? created + "\n" + L10n.get("history_undo_unavailable") : created
                        } else {
                            try await client.createFolder(name, parent: parent)
                            undo = try await PersistentOnlineUndo.uploaded(client, parent: parent, name: name,
                                content: ["": "directory"], account: account)
                        }
                        self.record(L10n.get("folder"), source: self.onlineLocation(), destination: self.onlineLocation(name), undo: undo)
                    }
                }
                try await self.load()
            }
        })
        alert.addAction(UIAlertAction(title: text("Abbrechen", "Cancel"), style: .cancel))
        present(alert, animated: true)
    }
    private func deleteAndRecord(_ client: any CommanderOnlineClient, item: OneDriveItem) async throws {
        let source = onlineLocation(item.name)
        if let remote = client as? RemoteFileClient {
            let undo = try await PersistentOnlineUndo.remoteRecoveryDelete(remote, item: item)
            record(deleteTitle, source: source, destination: remote.moveBackupLocation ?? L10n.get("remote_deleted"), undo: undo)
            return
        }
        let provider: String
#if targetEnvironment(macCatalyst)
        if let native = client as? OneDriveClient, let commander {
            try await commander.recycleOneDriveItem(item, client: native)
            provider = "OneDrive"
        } else if let cloud = client as? CloudFileClient {
            if scopedOnlineTrash, let commander { try await commander.recycleCloudItem(item, client: cloud) }
            else { try await cloud.moveToProviderTrash(item) }
            provider = cloud.profile.providerDisplayName
        } else {
            try await client.recycle(item)
            provider = "OneDrive"
        }
#else
        try await client.recycle(item)
        provider = "OneDrive"
#endif
        record(deleteTitle, source: source, destination: L10n.get("cloud_provider_trash", provider))
    }
    private func confirmRecycle(_ item: OneDriveItem) {
        let alert = UIAlertController(title: deleteTitle, message: deleteSummary(FileConfirmationSummary.name(item.name)), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: deleteTitle, style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.run(transfer: true, historyAction: "delete", scopedMutation: self.scopedOnlineTrash) { [weak self] in
                guard let self, let client = self.client else { return }
                try await self.deleteAndRecord(client, item: item)
                try await self.load()
            }
        })
        alert.addAction(UIAlertAction(title: text("Abbrechen", "Cancel"), style: .cancel))
        present(alert, animated: true)
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let picker = controller as? OnlineOperationDocumentPicker else { receiveLocal(urls); return }
        defer { picker.operationOwner = nil }
        guard let pendingExport else { return }
        cleanExport()
        if let opening = pendingExport.opening, let saved = urls.first {
            let open = { [weak commander] in
                let entry = FileEntry(url: saved, parent: nil)
                switch opening {
                case .standard: commander?.openDesktopEntry(entry)
                case .chooseApplication: commander?.openDesktopFile(entry, chooseApplication: true)
                }
            }
            // UIKit may deliver the saved URL while its picker is still
            // presented. The desktop opener needs the main window back.
            if controller.presentingViewController != nil { controller.dismiss(animated: true, completion: open) }
            else { open() }
        }
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard let picker = controller as? OnlineOperationDocumentPicker else { return }
        let cancelledExport = pendingExport != nil
        cleanExport()
        if cancelledExport { commander?.updateGlobalStatus(L10n.get("history_error_cancelled")) }
        picker.operationOwner = nil
    }
    private func cleanExport() {
        if let pendingExport {
            // Only remove the unique temporary directory created by this download.
            try? FileManager.default.removeItem(at: pendingExport.file.deletingLastPathComponent())
            self.pendingExport = nil
        }
    }
}

extension OneDriveBrowser: UITableViewDragDelegate, UITableViewDropDelegate {
    /// Complete the destination first. A failed/cancelled operation never
    /// removes its source; an unfinished folder may remain at the destination.
    private var supportsQueuedFileTransfers: Bool {
        client is OneDriveClient || cloudProfile.map { ["drive", "onedrive", "dropbox"].contains($0.kind) } == true
    }
    func receiveLocal(_ urls: [URL], parent: String? = nil, useCurrentFolder: Bool = true, move: Bool = false,
                      dropSourceIsCurrent: ((URL) -> Bool)? = nil, completion: @escaping () -> Void = {}) {
        guard !busy, authenticated, !urls.isEmpty, commander?.operationInProgress != true else { completion(); return }
        let destination = useCurrentFolder ? folders.last?.id : parent
        // Both native and known direct-provider trees carry publication and
        // original-target proofs through the common application queue.
        let queuedAdmission = supportsQueuedFileTransfers && commander?.canAdmitCloudTransfers == true && urls.allSatisfy { url in
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink != true else { return false }
            return values.isRegularFile == true || (values.isDirectory == true && (client is OneDriveClient || client.flatMap { CommanderProviderSourceIdentity.supported($0) } != nil))
        }
        if !queuedAdmission, commander?.allowTransferPaths(reading: move ? [] : urls, writing: move ? urls : []) == false {
            completion()
            return
        }
        let reservation = CommanderLocalReservation(reading: move ? [] : urls, writing: move ? urls : [])
            .including(reading: cloudProfile.map { [URL(fileURLWithPath: $0.configPath)] } ?? [])
        run(transfer: true, historyAction: move ? "move" : "copy", queueAdmission: queuedAdmission, independentDeletionReservation: reservation) { [weak self] in
            defer { completion() }
            guard let self, let client = self.client else { return }
            let account = try await client.accountIdentity()
            if queuedAdmission, let commander = self.commander, let session = commander.cloudTransferSession,
               let id = try await session.continueUploads(urls, target: .init(endpoint: client.clientID, account: account),
                   client: client, parent: destination, move: move, sourceIsCurrent: dropSourceIsCurrent) {
                self.presentExistingCloudTransfer(id, commander: commander, session: session)
                return
            }
            guard !queuedAdmission || self.commander?.allowTransferPaths(reading: move ? [] : urls, writing: move ? urls : []) != false else {
                self.completionNotice = L10n.get("transfer_paths_busy")
                return
            }
            for (index, url) in urls.enumerated() {
                self.activeOperationPaths = (url.path, try await self.destinationLocation(destination, name: url.lastPathComponent))
                self.transferProgress(index, total: urls.count, name: url.lastPathComponent)
                try Task.checkCancellation()
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                guard dropSourceIsCurrent?(url) != false else { throw CloudConnection.failure("remote_changed") }
                let moveAccess = move ? try CommanderLocalMoveAccess.capture(url) : nil
                let moveScope = try moveAccess?.open(for: url)
                defer { moveScope?.close() }
                let moveFingerprint = move ? try await CommanderLocalMoveAccess.fingerprint(url) : nil
                let folder = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
                guard let plan = try await self.destinationPlan(url.lastPathComponent, folder: folder, parent: destination, allowReplacement: true) else { continue }
                let name = plan.name
                let targetLocation = try await self.destinationLocation(destination, name: name)
                self.activeOperationPaths = (url.path, targetLocation)
                let before = try await RemoteContent.snapshotAsync(url)
                guard dropSourceIsCurrent?(url) != false else { throw CloudConnection.failure("remote_changed") }
                let container = FileManager.default.temporaryDirectory.appendingPathComponent("OpenCommander-OneDrive-" + UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: container, withIntermediateDirectories: false)
                defer { try? FileManager.default.removeItem(at: container) }
                let staged = container.appendingPathComponent(name)
                try await Task.detached { try FileManager.default.copyItem(at: url, to: staged) }.value
                let preparedSnapshot = try await RemoteContent.snapshotAsync(staged)
                guard dropSourceIsCurrent?(url) != false, preparedSnapshot == before else { throw CloudConnection.failure("cloud_changed") }
                let nativeTree = folder && client is OneDriveClient
                let providerTree = folder && CommanderProviderSourceIdentity.supported(client) != nil
                if queuedAdmission && (nativeTree || providerTree || plan.replacing?.isFolder != true) {
                    guard let commander = self.commander else { throw CancellationError() }
                    let checkpoint: CloudTransferCheckpoints.Checkpoint
                    if let existing = plan.replacing {
                        checkpoint = .replacement(try await PendingCloudReplacement.prepare(staged, sourceLocation: url.path,
                            existing: existing, client: client, parent: destination, moveOriginal: move ? url : nil,
                            moveDestination: move ? targetLocation : nil, moveAccess: moveAccess, moveFingerprint: moveFingerprint,
                            nativeTreePublication: nativeTree, providerTreePublication: providerTree))
                    } else {
                        checkpoint = .upload(try await PendingCloudUpload.prepare(staged, source: url.path, client: client,
                            parent: destination, account: account, moveOriginal: move ? url : nil,
                            moveDestination: move ? targetLocation : nil, moveAccess: moveAccess, moveFingerprint: moveFingerprint,
                            nativeTreePublication: nativeTree, providerTreePublication: providerTree))
                    }
                    try await commander.admitCloudCheckpoint(checkpoint)
                    self.completionNotice = L10n.get("transfer_queued")
                    continue
                }
                if queuedAdmission && commander?.allowForegroundCloudMutation() == false {
                    throw CloudConnection.failure("transfer_paths_busy")
                }
                var undo: CloudUndoPayload?
                var replacementJob: PendingCloudReplacement.Job?
                if let existing = plan.replacing {
                    if move {
                        let job = try await PendingCloudReplacement.prepare(staged, sourceLocation: url.path, existing: existing, client: client,
                            parent: destination, moveOriginal: url, moveDestination: targetLocation,
                            moveAccess: moveAccess, moveFingerprint: moveFingerprint)
                        let undo = try await PendingCloudReplacement.resumeMove(job, client: client)
                        self.record(L10n.get("move"), source: url.path, destination: targetLocation, undo: undo)
                        try self.finishCheckpoint { try PendingCloudReplacement.finish(job) }
                        continue
                    }
                    let job = try await PendingCloudReplacement.prepare(staged, sourceLocation: url.path, existing: existing, client: client, parent: destination)
                    replacementJob = job
                    let replacement = try await PendingCloudReplacement.resume(job, client: client)
                    undo = try PersistentOnlineUndo.replacement(client, record: replacement, account: account)
                    self.record(L10n.get("remote_recovery"), source: targetLocation, destination: try await self.destinationLocation(destination, name: replacement.previous.name))
                } else {
                    if !move {
                        let job = try await PendingCloudUpload.prepare(staged, source: url.path, client: client, parent: destination, account: account)
                        undo = try await PendingCloudUpload.resume(job, client: client)
                        self.record(L10n.get("copy"), source: url.path, destination: targetLocation, undo: undo)
                        try self.finishCheckpoint { try PendingCloudUpload.finish(job) }
                        continue
                    }
                    let job = try await PendingCloudUpload.prepare(staged, source: url.path, client: client,
                        parent: destination, account: account, moveOriginal: url, moveDestination: targetLocation,
                        moveAccess: moveAccess, moveFingerprint: moveFingerprint)
                    let moveUndo = try await PendingCloudUpload.resumeMove(job, client: client)
                    self.record(L10n.get("move"), source: url.path, destination: targetLocation, undo: moveUndo)
                    try self.finishCheckpoint { try PendingCloudUpload.finish(job) }
                    continue
                }
                self.record(L10n.get("copy"), source: url.path, destination: targetLocation, undo: move ? nil : undo)
                if let replacementJob { try self.finishCheckpoint { try PendingCloudReplacement.finish(replacementJob) } }
                if move {
                    try Task.checkCancellation()
                    let currentSnapshot = try await RemoteContent.snapshotAsync(url)
                    guard currentSnapshot == before else { throw CloudConnection.failure("cloud_changed") }
                    guard let undo else { throw CloudConnection.failure("cloud_undo_changed") }
                    let job = try await PendingLocalCloudMove.prepare(url, uploaded: undo, destinationLocation: targetLocation)
                    let moveUndo = try await PendingLocalCloudMove.resume(job, client: client)
                    self.record(L10n.get("move"), source: url.path, destination: targetLocation, undo: moveUndo)
                    try self.finishCheckpoint { try PendingLocalCloudMove.finish(job) }
                }
            }
            try await self.load()
        }
    }
    func receiveOnline(_ selection: OneDriveSelection, parent: String? = nil, useCurrentFolder: Bool = true, move: Bool) {
        let source = selection.browser
        guard !busy, authenticated, selection.generation == source.generation, !selection.items.isEmpty else { return }
        let destination = useCurrentFolder ? folders.last?.id : parent
        // Typed incoming native directories retain their original provider
        // source authority through the durable move/Undo protocol as well.
        let nativeDirectorySource = source.client is OneDriveClient || source.client.flatMap { CommanderProviderSourceIdentity.supported($0) } != nil
        let providerDirectoryTransfer = client.flatMap { CommanderProviderSourceIdentity.supported($0) } != nil &&
            (!move || nativeDirectorySource || source.client is OneDriveClient)
        let googleExportTarget = !move || client is OneDriveClient || client.flatMap { CommanderProviderSourceIdentity.supported($0) } != nil
        let queuedAdmission = supportsQueuedFileTransfers && source.supportsQueuedFileTransfers &&
            commander?.canAdmitCloudTransfers == true &&
            selection.items.allSatisfy {
                (!$0.isFolder && (($0.size.map { $0 >= 0 } ?? false) ||
                    (googleExportTarget && (source.client as? CloudFileClient)?.isGoogleNativeDocument($0) == true))) ||
                    ($0.isFolder && ((client is OneDriveClient && (!move || nativeDirectorySource)) || providerDirectoryTransfer))
            }
        run(transfer: true, historyAction: move ? "move" : "copy", queueAdmission: queuedAdmission) { [weak self] in
            guard let self, let targetClient = self.client, let sourceClient = source.client else { return }
            let sourceAccount = try await sourceClient.accountIdentity(), targetAccount = try await targetClient.accountIdentity()
            if queuedAdmission, let commander = self.commander, let session = commander.cloudTransferSession,
               let id = try await session.continueCrossTransfers(selection.items,
                   source: .init(endpoint: sourceClient.clientID, account: sourceAccount),
                   target: .init(endpoint: targetClient.clientID, account: targetAccount),
                   sourceClient: sourceClient, client: targetClient, parent: destination, move: move) {
                self.presentExistingCloudTransfer(id, commander: commander, session: session)
                if Self.clipboard?.selection === selection, move { Self.clipboard = nil }
                return
            }
            self.observeTransfer(sourceClient, preparingQueuedTransfer: queuedAdmission)
            defer { self.stopObservingTransfer(sourceClient) }
            for (index, item) in selection.items.enumerated() {
                self.activeOperationPaths = (try await source.destinationLocation(selection.parentID, name: item.name), try await self.destinationLocation(destination, name: item.name))
                self.transferProgress(index, total: selection.items.count, name: item.name)
                try Task.checkCancellation()
                let sourceLocation = try await source.destinationLocation(selection.parentID, name: item.name)
                // Validate ancestors with metadata, including collapsed/unloaded
                // tree targets. Never copy a folder into itself or descendants.
                // Two panes may use the same provider implementation while
                // being signed into different accounts. Only treat a move as
                // an in-provider atomic relocation when both the connection
                // identity and the account behind that connection match.
                let sameConnection = targetClient.clientID == sourceClient.clientID && targetAccount == sourceAccount
                let nativeGoogleMove = move && sameConnection && (sourceClient as? CloudFileClient)?.isGoogleNativeDocument(item) == true
                if nativeGoogleMove && selection.parentID == destination { continue }
                if sameConnection { try await targetClient.validateDestination(destination, excluding: item.id) }
                guard let plan = try await self.destinationPlan(item.name, folder: item.isFolder, parent: destination, excluding: move && sameConnection ? item.id : nil, allowReplacement: !nativeGoogleMove) else { continue }
                let name = plan.name
                let targetLocation = try await self.destinationLocation(destination, name: name)
                self.activeOperationPaths = (sourceLocation, targetLocation)
                let googleDirectoryMove = queuedAdmission && move && sameConnection && item.isFolder &&
                    (sourceClient as? CloudFileClient)?.profile.kind == "drive" &&
                    plan.replacing == nil && selection.parentID != destination
                if nativeGoogleMove || googleDirectoryMove, let cloud = sourceClient as? CloudFileClient {
                    guard let path = try targetClient.persistentPath(destination) else { throw CloudConnection.failure("cloud_changed") }
                    let parentID: String?
                    if let destination {
                        guard let id = try await targetClient.metadata(destination).providerID else { throw CloudConnection.failure("cloud_changed") }
                        parentID = id
                    } else { parentID = nil }
                    if queuedAdmission, let commander = self.commander {
                        let intent = try await cloud.prepareGoogleNativeRelocation(item, to: name, parentPath: path,
                                                                                   expectedParentID: parentID)
                        let job = try PendingCrossCloudMove.prepareGoogleRelocation(intent,
                            sourceLocation: sourceLocation, destinationLocation: targetLocation)
                        try await commander.admitCloudCheckpoint(.crossMove(job))
                        self.completionNotice = L10n.get("transfer_queued")
                        continue
                    }
                    let undo = try await cloud.moveGoogleNativeDocument(item, to: name, parentPath: path, expectedParentID: parentID)
                    self.record(L10n.get("move"), source: sourceLocation, destination: targetLocation, undo: undo)
                    continue
                }
                let queuedNativeDirectory = item.isFolder && targetClient is OneDriveClient && (!move || sourceClient is OneDriveClient || CommanderProviderSourceIdentity.supported(sourceClient) != nil)
                let queuedProviderDirectory = item.isFolder && providerDirectoryTransfer
                let queuedNativeOriginalMove = move && sameConnection && sourceClient is OneDriveClient && targetClient is OneDriveClient
                if queuedAdmission, move, sameConnection, plan.replacing == nil, selection.parentID != destination,
                   let cloud = sourceClient as? CloudFileClient, cloud.supportsProviderRelocation, let commander = self.commander {
                    let job = try await PendingCrossCloudMove.prepareProviderRelocation(item, client: cloud, parent: destination,
                        name: name, sourceLocation: sourceLocation, destinationLocation: targetLocation)
                    try await commander.admitCloudCheckpoint(.crossMove(job))
                    self.completionNotice = L10n.get("transfer_queued")
                    continue
                }
                let queueShape = !item.isFolder || queuedNativeDirectory || queuedProviderDirectory
                if queuedAdmission && queueShape && (plan.replacing?.isFolder != true || queuedNativeDirectory || queuedProviderDirectory || queuedNativeOriginalMove) && (!move || !sameConnection || plan.replacing != nil || queuedNativeOriginalMove) {
                    guard let commander = self.commander else { throw CancellationError() }
                    let job = try await PendingCrossCloudMove.prepare(item, source: sourceClient, target: targetClient,
                        parent: destination, name: name, sourceLocation: sourceLocation, destinationLocation: targetLocation,
                        replacing: plan.replacing, move: move)
                    try await commander.admitCloudCheckpoint(.crossMove(job))
                    self.completionNotice = L10n.get("transfer_queued")
                    continue
                }
                if queuedAdmission && commander?.allowForegroundCloudMutation() == false {
                    throw CloudConnection.failure("transfer_paths_busy")
                }
                if !move, item.isFolder, targetClient is OneDriveClient {
                    let job = try await PendingCrossCloudMove.prepare(item, source: sourceClient, target: targetClient,
                        parent: destination, name: name, sourceLocation: sourceLocation, destinationLocation: targetLocation,
                        replacing: plan.replacing, move: false)
                    let undo = try await PendingCrossCloudMove.resume(job, source: sourceClient, target: targetClient)
                    self.record(L10n.get("copy"), source: sourceLocation, destination: targetLocation, undo: undo)
                    try self.finishCheckpoint { try PendingCrossCloudMove.finish(job) }
                    continue
                }
                if move, let replacing = plan.replacing {
                    let job = try await PendingCrossCloudMove.prepare(item, source: sourceClient, target: targetClient,
                        parent: destination, name: name, sourceLocation: sourceLocation, destinationLocation: targetLocation, replacing: replacing)
                    let undo = try await PendingCrossCloudMove.resume(job, source: sourceClient, target: targetClient)
                    self.record(L10n.get("move"), source: sourceLocation, destination: targetLocation, undo: undo)
                    try self.finishCheckpoint { try PendingCrossCloudMove.finish(job) }
                    continue
                }
                if move && sameConnection {
                    let content = try await CommanderOnlineTools.contentSnapshot(sourceClient, item: item)
                    let parentPath = try sourceClient.persistentPath(selection.parentID)
                    // Name and parent change atomically; never rename the source first.
                    do { try await sourceClient.move(item, parent: destination, name: name) }
                    catch { self.rememberRecovery(sourceClient, source: sourceLocation); throw error }
                    let undo = try PersistentOnlineUndo.relocation(sourceClient, current: await sourceClient.metadata(item.id), content: content,
                        parent: selection.parentID, parentPath: parentPath, name: item.name, account: sourceAccount)
                    self.record(L10n.get("move"), source: sourceLocation, destination: targetLocation, undo: undo)
                    self.rememberRecovery(sourceClient, source: sourceLocation)
                } else {
                    if move {
                        let job = try await PendingCrossCloudMove.prepare(item, source: sourceClient, target: targetClient,
                            parent: destination, name: name, sourceLocation: sourceLocation, destinationLocation: targetLocation)
                        let undo = try await PendingCrossCloudMove.resume(job, source: sourceClient, target: targetClient)
                        self.record(L10n.get("move"), source: sourceLocation, destination: targetLocation, undo: undo)
                        try self.finishCheckpoint { try PendingCrossCloudMove.finish(job) }
                        self.rememberRecovery(sourceClient, source: sourceLocation)
                        continue
                    }
                    let snapshot = move ? try await sourceClient.remoteSnapshot(item) : [:]
                    let url = try await sourceClient.downloadTree(item)
                    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                    let content = try await Task.detached { try RemoteContent.snapshot(url) }.value
                    if move, !(sourceClient is OneDriveClient), content != snapshot { throw RemoteConnection.failure("remote_changed") }
                    let staged = url.deletingLastPathComponent().appendingPathComponent(name)
                    if staged != url { try FileManager.default.moveItem(at: url, to: staged) }
                    var undo: CloudUndoPayload?
                    var replacementJob: PendingCloudReplacement.Job?
                    if let existing = plan.replacing {
                        let job = try await PendingCloudReplacement.prepare(staged, sourceLocation: sourceLocation, existing: existing, client: targetClient, parent: destination)
                        replacementJob = job
                        let replacement = try await PendingCloudReplacement.resume(job, client: targetClient)
                        undo = try PersistentOnlineUndo.replacement(targetClient, record: replacement, account: targetAccount)
                        self.record(L10n.get("remote_recovery"), source: targetLocation, destination: try await self.destinationLocation(destination, name: replacement.previous.name))
                    } else {
                        if !move {
                            let job = try await PendingCloudUpload.prepare(staged, source: sourceLocation, client: targetClient, parent: destination, account: targetAccount)
                            undo = try await PendingCloudUpload.resume(job, client: targetClient)
                            self.record(L10n.get("copy"), source: sourceLocation, destination: targetLocation, undo: undo)
                            try self.finishCheckpoint { try PendingCloudUpload.finish(job) }
                            continue
                        }
                        try await targetClient.uploadTree(staged, parent: destination)
                        undo = try await PersistentOnlineUndo.uploaded(targetClient, parent: destination, name: name, content: content, account: targetAccount)
                    }
                    self.record(L10n.get("copy"), source: sourceLocation, destination: targetLocation, undo: move ? nil : undo)
                    if let replacementJob { try self.finishCheckpoint { try PendingCloudReplacement.finish(replacementJob) } }
                    if move {
                        // Verify the complete destination before changing the source.
                        guard let uploaded = try await targetClient.children(of: destination).first(where: { $0.name == name }) else { throw RemoteConnection.failure("remote_changed") }
                        let verified = try await targetClient.downloadTree(uploaded)
                        defer { try? FileManager.default.removeItem(at: verified.deletingLastPathComponent()) }
                        guard try await Task.detached(operation: { try RemoteContent.snapshot(verified) }).value == content else { throw RemoteConnection.failure("remote_changed") }
                        guard let undo else { throw CloudConnection.failure("cloud_undo_changed") }
                        guard try await sourceClient.accountIdentity() == sourceAccount else { throw CloudConnection.failure("cloud_undo_account") }
                        let job = try await PendingOnlineMove.prepare(sourceClient, item: item, content: content, uploaded: undo,
                            sourceLocation: sourceLocation, destinationLocation: targetLocation)
                        let moveUndo = try await PendingOnlineMove.resume(job, client: sourceClient, targetClient: targetClient)
                        self.record(L10n.get("move"), source: sourceLocation, destination: targetLocation,
                            undo: moveUndo)
                        try self.finishCheckpoint { try PendingOnlineMove.finish(job) }
                        self.rememberRecovery(sourceClient, source: sourceLocation)
                    }
                }
            }
            if Self.clipboard?.selection === selection, move { Self.clipboard = nil }
            self.treeChildren = [:]; source.treeChildren = [:]
            try await self.load()
            if source !== self { try await source.load() }
        }
    }
    func exportOnline(_ selection: OneDriveSelection, to directory: URL, move: Bool, binding: FileDropDestination,
                      paths: CommanderLocalReservation, reservation: CommanderLocalReservation) {
        guard !busy, selection.generation == generation, !selection.items.isEmpty else { return }
        let reservation = reservation.including(reading: cloudProfile.map { [URL(fileURLWithPath: $0.configPath)] } ?? [])
        let standardQueue = supportsQueuedFileTransfers && selection.items.allSatisfy { $0.isFolder ? !move : $0.size != nil }
        let iCloudQueue: Bool
        if let client, cloudProfile?.kind == "iclouddrive",
           let helper = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(CloudConnection.iCloudRuntimeExecutableName),
           FileManager.default.isExecutableFile(atPath: helper.path) {
            iCloudQueue = selection.items.allSatisfy { PendingCloudDownload.iCloudCopyClient($0, client: client, move: move) != nil }
        } else { iCloudQueue = false }
        let queuedAdmission = (standardQueue || iCloudQueue) && commander?.canAdmitCloudTransfers == true
        run(transfer: true, historyAction: move ? "move" : "copy", queueAdmission: queuedAdmission, independentDeletionReservation: reservation) { [weak self] in
            try await self?.exportOnlineItems(selection, to: directory, move: move, queuedAdmission: queuedAdmission,
                                              targetBinding: binding, preparedPaths: paths)
        }
    }
    private func presentExistingCloudTransfer(_ id: UUID, commander: ViewController, session: CommanderCloudTransferSession) {
        commander.showTransferQueue()
        commander.transferPanel?.focusJob(.cloud(id))
        completionNotice = session.queue.snapshot().first { $0.id == id }.map {
            L10n.get(CommanderTransferCard(cloud: $0).statusKey)
        }
    }

    private nonisolated static func downloadConflictNames(_ directory: URL, name: String,
                                                          binding: FileDropDestination) async throws -> [String]? {
        let names = try await Task.detached { () throws -> [String]? in
            guard binding.isCurrent else { throw CommanderArchiveFailure.destinationChanged }
            guard SafeFileOperations.exists(directory.appendingPathComponent(name)) else { return nil }
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            guard binding.isCurrent else { throw CommanderArchiveFailure.destinationChanged }
            return names
        }.value
        try Task.checkCancellation()
        return names
    }
    private func exportOnlineItems(_ selection: OneDriveSelection, to directory: URL, move: Bool, queuedAdmission: Bool = false,
                                   targetBinding: FileDropDestination? = nil, preparedPaths: CommanderLocalReservation? = nil) async throws {
#if DEBUG
            tracePreview("export start")
#endif
            guard let client = self.client else { return }
            let scope = directory.startAccessingSecurityScopedResource()
            defer { if scope { directory.stopAccessingSecurityScopedResource() } }
            let paths = selection.items.map { directory.appendingPathComponent($0.name) }
            let (binding, reservation) = try await Task.detached {
                guard let binding = targetBinding ?? FileDropDestination(directory), binding.isCurrent else {
                    throw CommanderArchiveFailure.destinationChanged
                }
                return (binding, preparedPaths ?? CommanderLocalReservation(writing: paths))
            }.value
            try Task.checkCancellation()
            if queuedAdmission, let commander, let session = commander.cloudTransferSession,
               let id = try await session.continueDownloads(selection.items, client: client, destination: directory, binding: binding, move: move) {
                presentExistingCloudTransfer(id, commander: commander, session: session)
                return
            }
            guard commander?.allowTransferPaths(reservation) != false else {
                completionNotice = L10n.get("transfer_paths_busy")
                return
            }
            for (index, item) in selection.items.enumerated() {
                self.activeOperationPaths = (try await self.destinationLocation(selection.parentID, name: item.name), directory.appendingPathComponent(item.name).path)
                self.transferProgress(index, total: selection.items.count, name: item.name)
                try Task.checkCancellation()
                let sourceLocation = try await self.destinationLocation(selection.parentID, name: item.name)
                if queuedAdmission {
                    var name = item.name, replace = false
                    if let names = try await Self.downloadConflictNames(directory, name: name, binding: binding) {
                        let alternative = OneDriveConflictNames.available(name, folder: item.isFolder, existing: names)
                        switch try await self.conflictChoice(name: name, alternative: alternative, canReplace: true) {
                        case .keepBoth: name = alternative
                        case .replace: replace = true
                        case .skip: continue
                        case .cancel: throw CancellationError()
                        }
                    }
                    guard let commander = self.commander else { throw CancellationError() }
                    let job = try await CloudDownloadPublication.prepare(item, client: client, destination: directory,
                        name: name, replace: replace, move: move, source: sourceLocation, targetBinding: binding)
                    try await commander.admitCloudCheckpoint(.download(job))
                    self.completionNotice = L10n.get("transfer_queued")
                    continue
                }
                let snapshot = move ? try await client.remoteSnapshot(item) : [:]
                let checkpoint: PendingCloudDownload.Job? = try await PendingCloudDownload.prepare(item, client: client,
                    destination: directory, move: move, targetBinding: binding)
#if DEBUG
                self.tracePreview("export checkpoint prepared")
#endif
                let url: URL
                if let checkpoint { url = try await PendingCloudDownload.resume(checkpoint, client: client) }
                else { url = try await client.downloadTree(item) }
#if DEBUG
                self.tracePreview("export download resumed")
#endif
                defer { if checkpoint == nil { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) } }
                let content = try await Task.detached { try RemoteContent.snapshot(url) }.value
#if DEBUG
                self.tracePreview("export content verified")
#endif
                if move, !(client is OneDriveClient), content != snapshot { throw RemoteConnection.failure("remote_changed") }
                var name = item.name, replace = false
                if let names = try await Self.downloadConflictNames(directory, name: name, binding: binding) {
#if DEBUG
                    self.tracePreview("export conflict requested")
#endif
                    let alternative = OneDriveConflictNames.available(name, folder: item.isFolder, existing: names)
                    switch try await self.conflictChoice(name: name, alternative: alternative, canReplace: true) {
                    case .keepBoth: name = alternative
                    case .replace: replace = true
                    case .skip:
                        if let checkpoint { try self.finishCheckpoint { try PendingCloudDownload.finish(checkpoint) } }
                        continue
                    case .cancel: throw CancellationError()
                    }
                }
                let destination = directory.appendingPathComponent(name)
                self.activeOperationPaths = (sourceLocation, destination.path)
                let replacing = replace
                let worker = Task.detached { () throws -> FileUndoRecord in
                    if let checkpoint { _ = try PendingCloudDownload.destination(checkpoint) }
                    guard binding.isCurrent else { throw CommanderArchiveFailure.destinationChanged }
                    let original = replacing ? try SafeFileOperations.snapshot(destination) : nil
                    let backup = try SafeFileOperations.copyReplacing(source: url, destination: destination, replace: replacing,
                        recoveryRoot: HostFileSystem.isCloudStorage(destination) ? SafeFileOperations.privateRecoveryRoot() : nil,
                        copy: { source, payload in
                            try Task.checkCancellation(); try FileManager.default.copyItem(at: source, to: payload)
                            guard try RemoteContent.snapshot(payload) == content else { throw RemoteConnection.failure("remote_changed") }
                            guard binding.isCurrent else { throw CommanderArchiveFailure.destinationChanged }
                            if let original, try SafeFileOperations.snapshot(destination) != original { throw SafeFileOperations.conflict(destination) }
                        }, publish: { payload, target in
                            try Task.checkCancellation()
                            guard binding.isCurrent else { throw CommanderArchiveFailure.destinationChanged }
                            if let original {
                                let previous = payload.deletingLastPathComponent().appendingPathComponent("previous")
                                guard try SafeFileOperations.snapshot(previous, rootName: target.lastPathComponent) == original else { throw SafeFileOperations.conflict(target) }
                            }
                            try FileManager.default.moveItem(at: payload, to: target)
                        })
                    let record = FileUndoRecord(source: url, destination: destination, replacedBackup: backup)
                    record.displaySource = sourceLocation
                    return record
                }
                let record = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                if !move { self.commander?.operationHistory.append(.copy(files: [record])) }
                // The local copy record already includes the online display
                // source and working Undo. Do not add a duplicate disabled row.
                if move { self.record(L10n.get("copy"), source: sourceLocation, destination: destination.path) }
                if let checkpoint, !move { try self.finishCheckpoint { try PendingCloudDownload.finish(checkpoint) } }
                if move {
                    guard try await client.remoteSnapshot(item) == snapshot else { throw CloudConnection.failure("cloud_undo_changed") }
                    guard let checkpoint else { throw CloudConnection.failure("cloud_undo_changed") }
                    let moveUndo = try await PendingCloudDownload.completeMove(checkpoint, client: client, record: record, sourceLocation: sourceLocation)
                    self.record(L10n.get("move"), source: sourceLocation, destination: destination.path,
                        undo: moveUndo)
                    try self.finishCheckpoint { try PendingCloudDownload.finish(checkpoint) }
                }
            }
            if Self.clipboard?.selection === selection, move { Self.clipboard = nil }
            self.treeChildren = [:]; try await self.load()
    }
    func receiveProviders(_ providers: [NSItemProvider], parent: String? = nil, useCurrentFolder: Bool = true, forceCopy: Bool = false, moveOverride: Bool? = nil) {
        guard !busy, authenticated, commander?.operationInProgress != true else { return }
        let target = useCurrentFolder ? folders.last?.id : parent
        let move = !forceCopy && (moveOverride ?? (commander?.moveMode == true))
        let expectedGeneration = generation
        // Prevent navigation changing the destination while provider loading.
        busy = true; updateNavigation()
        FileDropTransfer.load(providers) { [weak self] result in
            guard let self else { return }
            self.busy = false; self.updateNavigation()
            guard self.generation == expectedGeneration else {
                if case .success(let batch) = result { batch.releaseResources() }
                return
            }
            switch result {
            case .failure(let error):
                if let failure = error as? FileDropTransfer.Failure {
                    self.error(L10n.get(failure.rawValue))
                } else { self.error(HistoryFailure.presentation(error)) }
            case .success(let batch):
                if move && batch.items.contains(where: { !$0.isOriginal }) {
                    batch.releaseResources(); self.error(L10n.get("drop_original_unavailable")); return
                }
                let items = batch.items
                let dropItems = Dictionary(items.map { ($0.url.path, $0) }, uniquingKeysWith: { first, _ in first })
                self.receiveLocal(items.map(\.url), parent: target, useCurrentFolder: false, move: move,
                                  dropSourceIsCurrent: { dropItems[$0.path]?.isCurrent == true }) { batch.releaseResources() }
            }
        }
    }
    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard tableView === self.tableView, visibleItems.indices.contains(indexPath.row), !busy else { return nil }
        let item = visibleItems[indexPath.row]
        let itemLocation = onlineLocation(item.name)
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return UIMenu() }
            if !self.selectedIDs.contains(item.id) {
                self.selectedIDs = [item.id]
                self.selectionAnchor = item.id
                self.updateFileSelectionAppearance()
            }
            self.updateNavigation(); self.onActivate?()
            let targets = self.selectedItems
            let singleItem = targets.count == 1
            let singleItemAttributes: UIMenuElement.Attributes = singleItem ? [] : .disabled
            let canShare = self.authenticated && item.canShareFromMenu(selectedIDs: self.selectedIDs)
            var actions = [UIAction(title: L10n.get("open"), image: UIImage(systemName: "arrow.up.forward.app"), attributes: singleItemAttributes) { [weak self] _ in self?.openOnlineSelection() }]
            if singleItem && !item.isFolder {
                actions.append(UIAction(title: L10n.get("open_with"), image: UIImage(systemName: "app")) { [weak self] _ in
                    self?.openOnline(item, intent: .chooseApplication)
                })
            }
            actions.append(UIAction(title: self.text("Pfad kopieren", "Copy path")) { [weak self] _ in
                guard let self else { return }; UIPasteboard.general.string = self.onlineLocation(item.name)
            })
            if self.remoteProfile == nil {
                let folder = self.folders.map(\.name)
                let paths = targets.map { "/" + (folder + [$0.name]).joined(separator: "/") }.joined(separator: "\n")
                actions.append(UIAction(title: L10n.get("cloud_copy_online_path")) { _ in
                    UIPasteboard.general.string = paths
                })
            }
            if canShare && self.supportsShareLink(item, client: self.client) {
                actions.append(UIAction(title: L10n.get("cloud_share_menu"), image: UIImage(systemName: "link")) { [weak self] _ in self?.confirmShareLink(item) })
            }
            if self.client is OneDriveClient {
                actions.append(UIAction(title: self.text("OneDrive-Webseite öffnen", "Open OneDrive website")) { _ in UIApplication.shared.open(URL(string: "https://onedrive.live.com/")!) })
            } else if let website = self.cloudProfile?.website {
                actions.append(UIAction(title: L10n.get("cloud_open_provider_website")) { _ in UIApplication.shared.open(website) })
            }
            if singleItem && !item.isFolder { actions.append(UIAction(title: L10n.get("preview"), image: UIImage(systemName: "eye")) { [weak self] _ in self?.previewOnlineSelection() }) }
            if singleItem && !item.isFolder && CommanderNativeArchive.supports(item.name) {
                actions.append(UIAction(title: L10n.get("extract_archive"), image: UIImage(systemName: "archivebox")) { [weak self] _ in self?.commander?.extractSelection() })
            }
            actions += [UIAction(title: L10n.get("copy")) { [weak self] _ in self?.copyOnlineSelection(move: false) },
                        UIAction(title: L10n.get("cut")) { [weak self] _ in self?.copyOnlineSelection(move: true) },
                        UIAction(title: L10n.get("paste")) { [weak self] _ in self?.commander?.pasteClipboard() },
                        UIAction(title: L10n.get("rename_button"), attributes: singleItemAttributes) { [weak self] _ in self?.renameOnlineSelection() },
                        UIAction(title: L10n.get("duplicate")) { [weak self] _ in self?.duplicateOnlineSelection() },
                        UIAction(title: L10n.get("file_info")) { [weak self] _ in
                            self?.showOnlineInfo(item, expectedLocation: itemLocation)
                        },
                        UIAction(title: self.deleteTitle, attributes: .destructive) { [weak self] _ in self?.deleteOnlineSelection() }]
            return UIMenu(children: actions)
        }
    }
    func tableView(_ tableView: UITableView, itemsForBeginning session: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        CommanderDragDiagnostics.event("online drag beginning")
        guard !busy, authenticated, commander?.operationInProgress != true else { return [] }
        let dragged: [OneDriveItem]
        if tableView === treeView {
            guard let item = treeRows[indexPath.row].last else { return [] }; dragged = [item]
        } else {
            let item = visibleItems[indexPath.row]
            if !selectedIDs.contains(item.id) { selectedIDs = [item.id] }
            dragged = selectedItems
            // Replacing the source cell here can cancel a Catalyst drag before
            // UIKit has installed its lift preview. Update controls, not rows.
            updateNavigation(); onActivate?(); onStateChanged?()
        }
        session.localContext = self
        return dragged.map { item in
            let payload = OneDriveSelection(browser: self, items: [item], generation: generation)
            if tableView === treeView { payload.parentID = treeRows[indexPath.row].dropLast().last?.id }
            let provider = NSItemProvider()
            provider.suggestedName = item.name
            // Export the item as a file, including text files; inline text is
            // not a file promise that Finder can save as a named document.
            provider.preferredPresentationStyle = .attachment
            let type = item.isFolder ? UTType.folder : (UTType(filenameExtension: (item.name as NSString).pathExtension) ?? .data)
            let loadFile: (@escaping (URL?, Error?) -> Void) -> Progress = { [self] completion in
                let progress = Progress(totalUnitCount: 1)
                let task = Task { @MainActor in
                    do {
                        guard payload.generation == self.generation, let client = self.client else { throw OneDriveFailure.message("The OneDrive connection changed.") }
                        guard self.previewURLs.count < 128, self.retainedDragBytes < 1024 * 1024 * 1024 else { throw CloudConnection.failure("cloud_limit") }
                        let url = try await client.downloadTree(item)
                        do {
                            let size = try await Task.detached { try BoundedFolderSize.bytes(at: url) }.value
                            guard self.previewURLs.count < 128,
                                  size <= 1024 * 1024 * 1024 - self.retainedDragBytes else { throw CloudConnection.failure("cloud_limit") }
                            guard payload.generation == self.generation else { throw CloudConnection.failure("cloud_config_changed") }
                            try Task.checkCancellation()
                            self.retainedDragBytes += size
                        } catch { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()); throw error }
                        self.previewURLs.append(url)
                        CommanderDragDiagnostics.event("online drag file prepared")
                        completion(url, nil); progress.completedUnitCount = 1
                    } catch { completion(nil, error) }
                }
                progress.cancellationHandler = { task.cancel() }
                return progress
            }
            // Catalyst resolves public.file-url synchronously on its main thread.
            // Never publish a lazy URL that needs MainActor to finish downloading:
            // that blocks the drag loop and prevents the callback from running.
            provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { completion in
                loadFile { url, error in completion(url, false, error) }
            }
            let drag = UIDragItem(itemProvider: provider)
            drag.localObject = payload
            drag.previewProvider = { CommanderDragPreview.make(name: item.name, folder: item.isFolder) }
            return drag
        }
    }
    func tableView(_ tableView: UITableView, canHandle session: UIDropSession) -> Bool {
        guard !busy, authenticated, commander?.operationInProgress != true, !session.items.isEmpty else { return false }
        let online = session.items.compactMap { OneDriveSelection.resolve($0) }
        if let source = online.first {
            return online.count == session.items.count &&
                online.allSatisfy { $0.browser === source.browser && $0.generation == source.generation }
        }
        return session.items.allSatisfy { FileEntry.resolveDrag($0) != nil || FileDropTransfer.canLoad($0.itemProvider) }
    }
    func nativeFileDrop(_ point: CGPoint, urls: [URL], modifiers: Int, commit: Bool) -> Bool {
        guard !urls.isEmpty else { stopDropHover(); return false }
        guard !busy, authenticated, let window = view.window else { stopDropHover(); return false }
        let location = CGPoint(x: point.x * window.bounds.width, y: point.y * window.bounds.height)
        for table in [tableView, treeView] {
            let local = table.convert(location, from: window)
            guard let path = dropPath(table, at: local) else { continue }
            if commit {
                stopDropHover()
                onActivate?()
                receiveProviders(urls.map { FileDropTransfer.provider(for: $0) }, parent: path.last?.id, useCurrentFolder: false,
                    moveOverride: FileDropAction.externalMove(modifiers: modifiers, moveMode: commander?.moveMode == true))
            } else {
                dropTable = table; dropSession = nil; nativeDropPoint = location
                trackDropPath(table === treeView ? path : nil)
                dropIndicator.show(in: table, row: folderDropRow(in: table, at: local))
            }
            return true
        }
        stopDropHover(); return false
    }
    private func dropPath(_ table: UITableView, session: UIDropSession) -> [OneDriveItem]? {
        if CommanderPaneDrop.targetsOpenDirectory(session, destination: self) {
            guard CommanderVisibleHit.contains(FileDropTransfer.location(session, in: view), in: view),
                  folders.allSatisfy(\.canReceiveDrop) else { return nil }
            return folders
        }
        return dropPath(table, at: FileDropTransfer.location(session, in: table))
    }
    private func dropPath(_ table: UITableView, at point: CGPoint) -> [OneDriveItem]? {
        // UIKit can deliver the last hovered table's callback while a native
        // AppKit promise crosses the divider. A row's vertical hit alone must
        // never redirect a drop into a tree folder outside the pointer bounds.
        guard CommanderVisibleHit.contains(point, in: table) else { return nil }
        let row = table.indexPathForRow(at: point)
        let path: [OneDriveItem]
        if table === treeView {
            guard let row, treeRows.indices.contains(row.row) else { return nil }
            path = treeRows[row.row]
        } else if let row, visibleItems.indices.contains(row.row) {
            let item = visibleItems[row.row]
            guard item.remoteItem == nil, item.deleted == nil else { return nil }
            path = item.isFolder ? folders + [item] : folders
        } else {
            path = folders
        }
        return path.allSatisfy(\.canReceiveDrop) ? path : nil
    }
    private func allowsDrop(_ path: [OneDriveItem], session: UIDropSession) -> Bool {
        let selected = session.items.compactMap { OneDriveSelection.resolve($0) }
        let sameAccount = selected.filter { $0.browser.client === client }
        if selected.contains(where: { $0.generation != $0.browser.generation }) { return false }
        let ancestors = Set(path.map(\.id))
        if sameAccount.contains(where: { $0.items.contains(where: { $0.isFolder && ancestors.contains($0.id) }) }) { return false }
        if sameAccount.count == session.items.count, sameAccount.allSatisfy({ $0.parentID == path.last?.id }) { return false }
        return true
    }
    private func stopDropHover() {
        dropIndicator.clear()
        dropHoverWork?.cancel(); dropHoverWork = nil; dropTreeRead?.cancel(); dropTreeRead = nil; dropHoverKey = nil
        dropScrollTimer?.invalidate(); dropScrollTimer = nil; dropTable = nil; dropSession = nil; nativeDropPoint = nil
    }
    private func trackDrop(_ table: UITableView, session: UIDropSession) {
        dropTable = table; dropSession = session
        nativeDropPoint = nil
        let path = table === treeView && !CommanderPaneDrop.targetsOpenDirectory(session, destination: self) ? dropPath(table, session: session) : nil
        trackDropPath(path)
    }
    private func trackDropPath(_ path: [OneDriveItem]?) {
        let identifier = path.map(key)
        if identifier != dropHoverKey {
            dropHoverWork?.cancel(); dropTreeRead?.cancel(); dropHoverKey = identifier
            if let path, let identifier, !expanded.contains(identifier) {
                let epoch = generation
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.dropHoverKey == identifier, let client = self.client else { return }
                    self.dropTreeRead = Task { [weak self] in
                        do {
                            let children = try await client.children(of: path.last?.id)
                            try Task.checkCancellation()
                            guard let self, self.dropHoverKey == identifier, self.generation == epoch, self.client === client else { return }
                            let offset = self.treeView.contentOffset
                            self.treeChildren[identifier] = children; self.expanded.insert(identifier)
                            self.rebuildTree(); self.treeView.layoutIfNeeded(); self.treeView.setContentOffset(offset, animated: false)
                        } catch { /* Hover failure starts no operation and leaves current list unchanged. */ }
                    }
                }
                dropHoverWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: work)
            }
        }
        if dropScrollTimer == nil {
            dropScrollTimer = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let table = self.dropTable,
                          let point = self.dropSession.map({ FileDropTransfer.location($0, in: table) }) ?? self.nativeDropPoint.map({ table.convert($0, from: table.window) }) else { return }
                    guard table.bounds.contains(point) else { return }
                    let y = point.y - table.contentOffset.y
                    let delta: CGFloat = y < 24 ? -12 : y > table.bounds.height - 24 ? 12 : 0
                    if delta != 0 {
                        let lower = -table.adjustedContentInset.top, upper = max(lower, table.contentSize.height - table.bounds.height + table.adjustedContentInset.bottom)
                        table.setContentOffset(CGPoint(x: table.contentOffset.x, y: max(lower, min(upper, table.contentOffset.y + delta))), animated: false)
                    }
                }
            }
            if let timer = dropScrollTimer { RunLoop.main.add(timer, forMode: .common) }
        }
    }
    func tableView(_ tableView: UITableView, dropSessionDidExit session: UIDropSession) { stopDropHover() }
    func tableView(_ tableView: UITableView, dropSessionDidEnd session: UIDropSession) { stopDropHover() }
    func tableView(_ tableView: UITableView, dragSessionDidEnd session: UIDragSession) { stopDropHover() }
    private func folderDropRow(in table: UITableView, at point: CGPoint) -> IndexPath? {
        guard let row = table.indexPathForRow(at: point) else { return nil }
        if table === treeView || (visibleItems.indices.contains(row.row) && visibleItems[row.row].isFolder) {
            return row
        }
        return nil
    }
    func tableView(_ tableView: UITableView, dropSessionDidUpdate session: UIDropSession, withDestinationIndexPath destinationIndexPath: IndexPath?) -> UITableViewDropProposal {
        guard self.tableView(tableView, canHandle: session), let path = dropPath(tableView, session: session),
              allowsDrop(path, session: session) else { stopDropHover(); return UITableViewDropProposal(operation: .forbidden) }
        let archiveExport = session.items.contains { FileEntry.resolveDrag($0)?.zipPath != nil }
        let operation = FileDropAction.proposal(moveMode: commander?.moveMode == true, allowsMove: session.allowsMoveOperation, archive: archiveExport)
        guard operation != .forbidden else { stopDropHover(); return UITableViewDropProposal(operation: .forbidden) }
        trackDrop(tableView, session: session)
        let row = CommanderPaneDrop.targetsOpenDirectory(session, destination: self) ? nil : folderDropRow(in: tableView, at: FileDropTransfer.location(session, in: tableView))
        dropIndicator.show(in: tableView, row: row)
        return UITableViewDropProposal(operation: operation, intent: row == nil ? .unspecified : .insertIntoDestinationIndexPath)
    }
    func tableView(_ tableView: UITableView, performDropWith coordinator: UITableViewDropCoordinator) {
        commitPaneDrop(tableView, session: coordinator.session, items: coordinator.items.map { $0.dragItem },
                       operation: coordinator.proposal.operation)
    }

    func commitPaneDrop(_ tableView: UITableView, session: UIDropSession, items: [UIDragItem], operation: UIDropOperation) {
        guard operation == .copy || operation == .move else { return }
        let selections = items.compactMap { OneDriveSelection.resolve($0) }
        selections.forEach { $0.claimInternalDrop() }
        stopDropHover()
        guard self.tableView(tableView, canHandle: session), let path = dropPath(tableView, session: session),
              allowsDrop(path, session: session) else { return }
        onActivate?()
        let destination = path.last?.id
        if let source = selections.first {
            guard selections.count == items.count, selections.allSatisfy({ $0.browser === source.browser && $0.generation == source.generation }) else { return }
            let combined = OneDriveSelection(browser: source.browser, items: selections.flatMap(\.items), generation: source.generation)
            combined.parentID = source.parentID
            receiveOnline(combined, parent: destination, useCurrentFolder: false, move: operation == .move)
        } else {
            let local = items.compactMap { FileEntry.resolveDrag($0) }
            if local.contains(where: { $0.zipPath != nil }) {
                receiveProviders(items.map {
                    FileEntry.resolveDrag($0)?.dragProvider ?? $0.itemProvider
                }, parent: destination, useCurrentFolder: false, forceCopy: true)
            } else if local.count == items.count {
                // Our local pane already carries the real URL. Do not round-trip
                // it through a generic provider UTI, which may be public.item.
                receiveLocal(local.map(\.url), parent: destination, useCurrentFolder: false, move: operation == .move)
            } else {
                receiveProviders(items.map { $0.itemProvider }, parent: destination, useCurrentFolder: false,
                                 moveOverride: FileDropAction.externalMove(moveMode: commander?.moveMode == true))
            }
        }
    }
    func tableView(_ tableView: UITableView, dragSessionIsRestrictedToDraggingApplication session: UIDragSession) -> Bool { false }
    func tableView(_ tableView: UITableView, dragSessionAllowsMoveOperation session: UIDragSession) -> Bool { true }
}
#endif
