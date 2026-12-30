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

class ViewController: UIViewController {
#if targetEnvironment(macCatalyst)
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        DesktopBridge.shared?.registerMainWindowCloseHandler { [weak self] completion in
            guard let self else { completion(true); return }
            self.prepareToCloseWindow(completion)
        }
        DesktopBridge.shared?.registerMainWindowForwardDeleteHandler { [weak self] removeCompleted in
            guard let self, !self.windowClosePending, self.presentedViewController == nil,
                  self.cloudWizard == nil, self.helpPanel?.ownsKeyboardFocus != true, !self.isEditingFileText else { return false }
            if let settings = self.settingsPanel {
                guard !removeCompleted, let locations = settings.topViewController as? DesktopLocationSettingsViewController else { return false }
                return locations.handleForwardDelete()
            }
            if let queue = self.transferPanel, queue.isFirstResponder {
                return queue.handleForwardDelete(removeCompleted: removeCompleted)
            }
            guard !removeCompleted,
                  !self.operationInProgress || self.canRequestIndependentLocalDeletion else { return false }
            self.presentDeleteSelection(permanent: (DesktopBridge.shared?.dragModifierKeys() ?? 0) & 4 != 0)
            return true
        }
        DesktopBridge.shared?.registerMainWindowPaneTransferHandler { [weak self] move in
            guard let self, !self.windowClosePending, !self.operationInProgress,
                  self.presentedViewController == nil, self.cloudWizard == nil, self.settingsPanel == nil,
                  self.helpPanel?.ownsKeyboardFocus != true, self.transferPanel?.isFirstResponder != true,
                  !self.isEditingFileText, self.activePane != nil else { return false }
            self.transferToOtherPane(move: move)
            return true
        }
        DesktopBridge.shared?.registerFileDropTarget("commander-main", handler: { [weak self] point, urls, modifiers, commit in
            guard let self else { return false }
            if !urls.isEmpty, self.windowClosePending || self.presentedViewController != nil || self.operationInProgress ||
                self.externalDropInProgress || self.fileOperationInProgress { return false }
            let left = self.leftPane.nativeFileDrop(point, urls: urls, modifiers: modifiers, commit: commit)
            let right = self.rightPane.nativeFileDrop(point, urls: urls, modifiers: modifiers, commit: commit)
            return left || right
        })
        updateDesktopWindowTitle()
    }

    func prepareToCloseWindow(_ completion: @escaping (Bool) -> Void) {
        guard !windowClosePending, !operationInProgress, !fileOperationInProgress,
              !externalDropInProgress else { completion(false); return }
        windowClosePending = true
        let wasInteractive = view.isUserInteractionEnabled
        view.isUserInteractionEnabled = false
        checkWindowClose(pauseRequested: false) { [weak self] ready in
            self?.windowClosePending = false
            self?.view.isUserInteractionEnabled = wasInteractive
            completion(ready)
        }
    }

    func checkWindowClose(pauseRequested: Bool, completion: @escaping (Bool) -> Void) {
        let checked: (Bool, Bool) -> Void = { [weak self] localActive, localSaveFailed in
            guard let self else { completion(true); return }
            let cloudActive = self.cloudTransferQueue?.hasWindowCloseWork == true
            if (localActive || pauseRequested) && localSaveFailed ||
                (cloudActive || pauseRequested) && self.cloudTransferQueue?.storeFailed == true {
                self.updateGlobalStatus(L10n.get("transfer_store_error"))
                completion(false)
                return
            }
            guard localActive || cloudActive else { completion(true); return }
            if !pauseRequested {
                self.updateGlobalStatus(L10n.get("transfer_pausing"))
                if localActive { self.transferQueue?.controlAll(.pause) }
                if cloudActive {
                    do { try self.cloudTransferQueue?.pauseAll() }
                    catch {
                        self.updateGlobalStatus(L10n.get("transfer_store_error"))
                        completion(false)
                        return
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self else { completion(true); return }
                self.checkWindowClose(pauseRequested: true, completion: completion)
            }
        }
        if let transferQueue { transferQueue.windowCloseStatus(checked) }
        else { checked(false, false) }
    }
#endif
    struct HistoryEnvelope: Codable { var history: [OperationType]; var transferIDs: Set<UUID> }
    var recordedTransferIDs = Set<UUID>()
    var loadingOperationHistory = true
#if targetEnvironment(macCatalyst)
    var durableHistory: CommanderHistoryStore?
    var desktopDataDirectory: URL {
        if let profile = CommanderProfile.alternate { return profile.directory }
#if DEBUG
        let fixture = AppDelegate.macUITestRoot
#else
        let fixture: URL? = nil
#endif
        return CommanderDesktopDataDirectory.root(home: HostFileSystem.homeDirectory,
            bundleIdentifier: Bundle.main.bundleIdentifier, fixture: fixture)
    }
    var historyStoreFailed = false
    var historyHasPendingChanges = false
    var durableHistoryDirectory: URL {
#if DEBUG
        if CommanderRuntimeHooks.isMacUITestHost, let root = AppDelegate.macUITestRoot {
            // A bounded acceptance-history seed can be imported after the test
            // app's first empty launch. Give that one-time seed its own store;
            // repeated launches then preserve its actual Undo/completion state.
            let seeded = UserDefaults.commander.string(forKey: "acceptance_history_root") == root.path
            return root.appendingPathComponent(seeded ? "HistorySeeded" : "History")
        }
#endif
        return desktopDataDirectory.appendingPathComponent("History")
    }
#endif
    var renameRecoveryInProgress = false
    var renameRecoveryFailed = false
    var renameJournalRoot: URL {
#if targetEnvironment(macCatalyst)
        return desktopDataDirectory.appendingPathComponent("RenameBatches")
#else
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenCommander/RenameBatches")
#endif
    }
    func finishRenameReceipt(_ record: FileUndoRecord) throws {
        guard let batch = record.renameBatchID, record.renameEntryID != nil else { return }
        try CommanderRenameJournal(root: renameJournalRoot, id: batch).finish(record)
    }
    func recoverRenameHistory() {
        let root = renameJournalRoot
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        renameRecoveryInProgress = true
        updateGlobalStatus(L10n.get("rename_recovery_loading"))
        DispatchQueue.global(qos: .utility).async {
            do {
                let recovery = try CommanderRenameJournal.recovery(root: root)
                DispatchQueue.main.async {
                    let oldIDs = Set(self.operationHistory.flatMap { operation -> [UUID] in
                        if case .move(let records) = operation { return records.compactMap(\.renameEntryID) }; return []
                    })
                    let imported = recovery.records.compactMap(\.renameEntryID).filter { !oldIDs.contains($0) }.count
                    do { self.operationHistory = try CommanderRenameJournal.merge(self.operationHistory, recovery: recovery) }
                    catch {
                        self.renameRecoveryInProgress = false; self.renameRecoveryFailed = true
                        if !self.operationInProgress { self.updateGlobalStatus(L10n.get("rename_recovery_failed")) }; return
                    }
                    self.renameRecoveryInProgress = false
                    if !self.operationInProgress {
                        self.updateGlobalStatus(imported > 0 ? L10n.get("rename_recovery_found", String(imported)) : L10n.get("ready"))
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.renameRecoveryInProgress = false; self.renameRecoveryFailed = true
                    if !self.operationInProgress { self.updateGlobalStatus(L10n.get("rename_recovery_failed")) }
                }
            }
        }
    }
    struct FileClipboard {
        let urls: [URL]
        let move: Bool
        let changeCount: Int
    }

    var operationHistory: [OperationType] = [] {
        didSet {
            guard !loadingOperationHistory else { return }
            persistOperationHistory()
            DispatchQueue.main.async {
                if self.isViewLoaded, self.historyPanel != nil { self.rebuildHistoryPanel() }
            }
        }
    }
    func mirrorLegacyHistory() {
#if targetEnvironment(macCatalyst)
        // Preserve the original migration input when opening/importing the
        // durable store failed. An empty UI must never overwrite that evidence.
        guard durableHistory != nil else { return }
#endif
        autoreleasepool {
            if let data = try? JSONEncoder().encode(operationHistory) {
                UserDefaults.commander.set(data, forKey: "operation_history_v1")
            }
            if let data = try? JSONEncoder().encode(HistoryEnvelope(history: operationHistory, transferIDs: recordedTransferIDs)) {
                UserDefaults.commander.set(data, forKey: "operation_history_v2")
            }
        }
    }
    func persistOperationHistory() {
#if targetEnvironment(macCatalyst)
        historyHasPendingChanges = true
        do {
            guard let store = durableHistory else { throw CommanderHistoryStore.Failure.unavailable }
            try store.replace(history: operationHistory, transferIDs: recordedTransferIDs)
            historyStoreFailed = false; historyHasPendingChanges = false
        } catch {
            historyStoreFailed = true
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isViewLoaded, self.historyStoreFailed else { return }
                self.updateGlobalStatus(L10n.get("history_store_error"))
            }
        }
#endif
        // Keep the older application format available for a reversible install.
        // It is a compatibility mirror, never cloud cleanup authorization.
        mirrorLegacyHistory()
    }
    func restoreOperationHistory() {
        loadingOperationHistory = true
#if !targetEnvironment(macCatalyst)
        if let data = UserDefaults.commander.data(forKey: "operation_history_v2"), data.count <= 128 * 1024 * 1024,
           let saved = try? JSONDecoder().decode(HistoryEnvelope.self, from: data) {
            recordedTransferIDs = saved.transferIDs; operationHistory = saved.history
        } else if let data = UserDefaults.commander.data(forKey: "operation_history_v1"), data.count <= 128 * 1024 * 1024,
                  let history = try? JSONDecoder().decode([OperationType].self, from: data) {
            operationHistory = history
        }
#endif
#if targetEnvironment(macCatalyst)
        do {
            var checkpoint: ((String) throws -> Void)?
#if DEBUG
            if CommanderRuntimeHooks.isMacUITestHost,
               ProcessInfo.processInfo.arguments.contains("--mac-parity-history-commit"), let root = AppDelegate.macUITestRoot,
               UUID(uuidString: String(root.lastPathComponent.dropFirst("OpenCommander-MacUITest-".count))) != nil {
                checkpoint = { event in
                    let flag = root.appendingPathComponent("FailHistoryPublication.txt")
                    if let data = try? Data(contentsOf: flag), data.count <= 64,
                       String(data: data, encoding: .utf8) == event { throw POSIXError(.ENOSPC) }
                }
            }
#endif
            let store = try CommanderHistoryStore(directory: durableHistoryDirectory,
                migrationLoader: {
                    try CommanderHistoryStore.legacySnapshot(
                        v2: UserDefaults.commander.data(forKey: "operation_history_v2"),
                        v1: UserDefaults.commander.data(forKey: "operation_history_v1"))
                }, checkpoint: checkpoint)
            let saved = try store.snapshot()
            durableHistory = store; recordedTransferIDs = saved.transferIDs; operationHistory = saved.history
            historyStoreFailed = false
        } catch { historyStoreFailed = true }
#endif
        loadingOperationHistory = false
    }
#if targetEnvironment(macCatalyst)
    /// Legacy foreground cloud operations still own their Pending journals.
    /// They may release those journals only after the visible History has a
    /// durable acknowledgement, rather than relying on didSet's UI-only error.
    func requireDurableOperationHistory() throws {
        guard durableHistory != nil else { throw CommanderHistoryStore.Failure.unavailable }
        if historyHasPendingChanges { persistOperationHistory() }
        guard !historyStoreFailed, !historyHasPendingChanges else { throw CommanderHistoryStore.Failure.unavailable }
    }
    func hasCloudHistoryCommit(_ id: UUID) throws -> Bool {
        guard let durableHistory else { throw CommanderHistoryStore.Failure.unavailable }
        return try durableHistory.hasCloudCommit(id)
    }
    /// Called only with a verified queue receipt. The fsynced History envelope
    /// owns the deduplication marker before the Pending checkpoint is removed.
    func acceptCloudTransferHistory(_ id: UUID, operations: [OperationType]) throws {
        guard let store = durableHistory else { throw CommanderHistoryStore.Failure.unavailable }
        do {
            // An earlier ordinary save may have failed before publication.
            // Commit those still-visible changes before appending a cloud row.
            if historyHasPendingChanges {
                try store.replace(history: operationHistory, transferIDs: recordedTransferIDs)
                historyHasPendingChanges = false
            }
            applyDurableHistory(try store.acceptCloud(id: id, operations: operations))
            historyStoreFailed = false
        } catch {
            // An error after rename may still have committed the cloud row and
            // completion marker. Reflect that authoritative envelope before a
            // retry; do not overwrite it with an earlier in-memory array.
            if !historyHasPendingChanges, !store.unavailable, let saved = try? store.snapshot() { applyDurableHistory(saved) }
            historyStoreFailed = true
            if isViewLoaded { updateGlobalStatus(L10n.get("history_store_error")) }
            throw error
        }
    }
#if DEBUG
    @objc func commitHistoryAcceptanceFixture() {
        guard CommanderRuntimeHooks.isMacUITestHost,
              ProcessInfo.processInfo.arguments.contains("--mac-parity-history-commit"),
              let root = AppDelegate.macUITestRoot,
              UUID(uuidString: String(root.lastPathComponent.dropFirst("OpenCommander-MacUITest-".count))) != nil else { return }
        struct Receipt: Decodable { let id: UUID; let operations: [OperationType] }
        do {
            let bytes = try Data(contentsOf: root.appendingPathComponent("HistoryReceipt.json"))
            guard bytes.count <= 32 * 1024 else { return }
            let receipt = try JSONDecoder().decode(Receipt.self, from: bytes)
            guard receipt.operations.count == 1, case .cloud(let record) = receipt.operations[0],
                  record.undo == nil, record.failure == nil, record.status == nil, record.actionKey == "copy",
                  record.identifier == receipt.id.uuidString,
                  record.source == root.appendingPathComponent("Left/Alpha.txt").path,
                  record.destination == root.appendingPathComponent("Right/Alpha.txt").path else { return }
            do {
                try acceptCloudTransferHistory(receipt.id, operations: receipt.operations)
                try Data(("accepted:" + receipt.id.uuidString).utf8).write(to: root.appendingPathComponent("HistoryReceiptResult.txt"), options: .atomic)
            } catch {
                try Data(("failed:" + receipt.id.uuidString).utf8).write(to: root.appendingPathComponent("HistoryReceiptResult.txt"), options: .atomic)
            }
        } catch { }
    }
#endif
    func applyDurableHistory(_ saved: CommanderHistoryStore.Snapshot) {
        loadingOperationHistory = true
        recordedTransferIDs = saved.transferIDs; operationHistory = saved.history
        loadingOperationHistory = false
        mirrorLegacyHistory()
        if isViewLoaded, historyPanel != nil { rebuildHistoryPanel() }
    }

#endif

    struct ThemeColors {
        let appBackground: UIColor
        let headerBackground: UIColor
        let headerText: UIColor
        let panelBackground: UIColor
        let panelBorder: UIColor
        let columnBackground: UIColor
        let columnBorder: UIColor
        let columnHeaderBackground: UIColor
        let primaryText: UIColor
        let secondaryText: UIColor
        let treeBackground: UIColor
        let fileBackground: UIColor
        let pathBackground: UIColor
        let pathBorder: UIColor
        let buttonBackground: UIColor
        let buttonBorder: UIColor
        let buttonText: UIColor
        let selectionBackground: UIColor

        init(darkMode: Bool) {
            // Shared Linux desktop palette, rendered with native UIKit controls.
            let bg = UIColor(hex: darkMode ? "#171e2d" : "#eaf0fa")
            let panel = UIColor(hex: darkMode ? "#242e40" : "#ffffff")
            let inset = UIColor(hex: darkMode ? "#1c2638" : "#f0f4fc")
            let foreground = UIColor(hex: darkMode ? "#e8eef9" : "#202c43")
            let border = UIColor(hex: darkMode ? "#40516b" : "#c9d6e8")
            appBackground = bg; headerBackground = panel; panelBackground = panel
            columnBackground = panel; fileBackground = panel; treeBackground = inset
            columnHeaderBackground = inset; pathBackground = inset; buttonBackground = panel
            panelBorder = border; columnBorder = border; pathBorder = border; buttonBorder = border
            primaryText = foreground; headerText = foreground; buttonText = foreground
            secondaryText = UIColor(hex: darkMode ? "#afbed3" : "#53647c")
            selectionBackground = UIColor(hex: darkMode ? "#334f76" : "#dceaff")
        }
    }

    var darkMode = false
    var theme: ThemeColors!

    var leftPane: CommanderPane!
    var rightPane: CommanderPane!
    weak var activePane: CommanderPane? {
        didSet {
#if targetEnvironment(macCatalyst)
            if transferPanel?.isFirstResponder == true {
                transferPanel?.resignFirstResponder()
                activePane?.focusDisplayedFileList()
            }
            leftPane?.updateActiveAppearance()
            rightPane?.updateActiveAppearance()
            updateDesktopWindowTitle()
            updateActiveLocationHighlight()
#endif
        }
    }
    weak var extractActionButton: UIButton?
    weak var desktopActionToolbar: CompactActionToolbar?
    weak var hiddenActionButton: UIButton?
    weak var activeDragPane: CommanderPane?
    var externalDropInProgress = false
    var fileOperationInProgress = false
#if targetEnvironment(macCatalyst)
    struct PendingFilePreparation {
        let cancellation: FileOperationCancellation
        let finish: () -> Void
    }
    var pendingFilePreparation: PendingFilePreparation? {
        didSet { cancelFilePreparationButton?.isHidden = pendingFilePreparation == nil }
    }
    var activeFilePreparations = 0
    var cancelFilePreparationButton: UIButton?
#endif
    var historyExpanded = false
    var historyPage = 0
    weak var historyPreviewScroll: CommanderHistoryScrollView?
    var moveMode = false
    var operationInProgress = false
    let operationCancellation = FileOperationCancellation()
    var cancelOperationButton: UIButton?
#if targetEnvironment(macCatalyst)
    var settingsPanel: UINavigationController?
    var helpPanel: CommanderHelpPanel?
    var cloudSetupTask: Task<Void, Never>?
    var cloudUndoTask: Task<Void, Never>?
    var cloudWizard: CloudSetupPanel?
    var operationHelpButton: UIButton?
    var settingsDiscoveryPending = false
    var operationSettingsButton: UIButton?
    var deferredAppearanceStatus: String?
    var transferQueue: DurableTransferQueue?
    var windowClosePending = false
    var deletionBatches: [UUID: CommanderDeletionBatch] = [:]
    var cloudTransferQueue: CloudTransferQueue?
    var cloudTransferSession: CommanderCloudTransferSession?
    var cloudTransferStoreUnavailable = false
    var transferCoordinator: CommanderTransferCoordinator?
    var cloudTransferJobs: [CloudTransferQueue.Job] = []
#if DEBUG
    var cardFixtureCoordinator: CommanderTransferCoordinator?
#endif
    var transferPanel: TransferQueuePanel?
    var closedTransferPanel: TransferQueuePanel?
    weak var transferDock: UIView?
    var transferHeight: NSLayoutConstraint?
    let minimumTransferHeight: CGFloat = 120
    let defaultTransferHeight: CGFloat = 300
    var transferJobs: [DurableTransferQueue.Job] = []
    var transferParallelism = 2
    var transferStoreError: String?
#endif
#if !targetEnvironment(macCatalyst)
    weak var mobilePaneStack: UIStackView?
    var focusedMobilePane: String?
    var showStorageSourcesOnAppearance = false
    weak var singleFilePicker: UIDocumentPickerViewController?
    var checkingSharedDownloads = false
    var sharedDownloadToOpen: URL?
    var scheduledSharedPreview = false
    weak var sharedDownloadOnboarding: UINavigationController?
    var mobileDocumentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        checkSharedDownloads()
    }

    @objc func checkSharedDownloads() {
        guard isViewLoaded, !checkingSharedDownloads else { return }
        checkingSharedDownloads = true
        let destination = SharedDownloads.downloads(in: mobileDocumentsURL)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // The inbox may not be present on installations that have never shared.
            let result = Result { () -> SharedDownloads.ImportResult in
                guard let inbox = try? SharedDownloads.inbox() else { return .init() }
                return try SharedDownloads.importPending(from: inbox, into: destination)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.checkingSharedDownloads = false
                switch result {
                case .success(let imported):
                    if let first = imported.files.first { self.sharedDownloadToOpen = first }
                    if imported.failed { self.updateGlobalStatus(L10n.get("history_error_generic")) }
                case .failure:
                    self.updateGlobalStatus(L10n.get("history_error_generic"))
                }
                if self.sharedDownloadToOpen != nil {
                    self.showStorageSourcesOnAppearance = false
                    self.openPendingSharedDownload()
                } else if self.showStorageSourcesOnAppearance, self.presentedViewController == nil,
                          self.viewIfLoaded?.window != nil {
                    self.showStorageSourcesOnAppearance = false
                    self.presentStorageSources()
                    self.sharedDownloadOnboarding = self.presentedViewController as? UINavigationController
                }
            }
        }
    }

    func openPendingSharedDownload() {
        guard let url = sharedDownloadToOpen, UIApplication.shared.applicationState == .active else { return }
        if let onboarding = sharedDownloadOnboarding, onboarding === presentedViewController,
           onboarding.topViewController is StorageSourcesController, !onboarding.isBeingDismissed {
            sharedDownloadOnboarding = nil
            dismiss(animated: true) { [weak self] in self?.openPendingSharedDownload() }
            return
        }
        guard presentedViewController == nil, !operationInProgress else {
            if !scheduledSharedPreview {
                scheduledSharedPreview = true
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(500)) { [weak self] in
                    self?.scheduledSharedPreview = false
                    self?.openPendingSharedDownload()
                }
            }
            return
        }
        sharedDownloadToOpen = nil
        let pane = activePane ?? leftPane!
        openLocation(url.deletingLastPathComponent(), in: pane, persistPath: false)
        // The pane lists the folder asynchronously. Open the imported file
        // immediately and let the listing select its row when it arrives.
        let entry = FileEntry(url: url, parent: pane.currentDirectory, knownDirectory: false)
        pane.revealSharedDownload(entry)
        if entry.opensInPaneByDefault() {
            pane.openDirectory(entry)
        } else {
            openExternal(entry)
        }
    }

    func toggleMobilePane(_ pane: CommanderPane) {
        guard !operationInProgress else { return }
        focusedMobilePane = focusedMobilePane == pane.title ? nil : pane.title
        activePane = pane
        applyMobilePaneLayout()
    }
    func applyMobilePaneLayout() {
        for (index, view) in (mobilePaneStack?.arrangedSubviews ?? []).enumerated() {
            view.isHidden = focusedMobilePane != nil && focusedMobilePane != String(index + 1)
            let identifier = "FocusPane-\(index + 1)"
            func update(_ view: UIView) {
                if let button = view as? UIButton, button.accessibilityIdentifier == identifier {
                    button.isSelected = focusedMobilePane != nil
                    button.accessibilityLabel = L10n.get(focusedMobilePane == nil ? "mobile_focus" : "mobile_two_panes")
                    button.setImage(UIImage(systemName: focusedMobilePane == nil ? "arrow.up.left.and.arrow.down.right" : "rectangle.split.2x1"), for: .normal)
                }
                view.subviews.forEach(update)
            }
            update(view)
        }
    }
#endif
    var fileClipboard: FileClipboard?
    weak var folderPickerPane: CommanderPane?
    var folderPickerAppliesToBothPanes = false
    weak var storageLocationsStack: UIStackView?
    var storageLocationsRefreshGeneration = 0
    var storageLocationsRefreshPending = false
    var lastLocationsFingerprint: Data?
#if targetEnvironment(macCatalyst)
    var locationBarInteraction: DesktopLocationBarInteraction?
    var lastDiscoveredLocations: [HostFileSystem.StorageLocation] = []
    var ejectableStorageLocations: [String: URL] = [:]
    var unmountedStorageDevices: [[String: String]] = []
    var unmountedStorageRefresh: UUID?
    var mountingStorageDevice: String?
    func cloudMenuSelection(for urls: [URL]) -> HostFileSystem.CloudMenuSelection? {
        HostFileSystem.cloudMenuSelection(for: urls, locations: lastDiscoveredLocations)
    }
    var connectedIPhones: [String] = []
    var deferredLocations: [HostFileSystem.StorageLocation]?
    var pendingDisconnectedMounts: [String: HostFileSystem.StorageLocation] = [:]
    let locationBookmarkCache = DesktopLocationBookmarkCache()
    let locationPreparation = DesktopLocationPreparation()
    var startupPlaceholderRevisions: [String: UUID] = [:]
    let localStatusPreparation = DesktopLocationPreparation()
    var globalStatusRevision: UInt64 = 0
#endif
    var securityScopedURLs: [URL] = []
    var failedRestoredPaneTitles = Set<String>()
#if !targetEnvironment(macCatalyst)
    weak var mediaImportPane: CommanderPane?
    var mediaImportInProgress = false
#endif
    var fullDiskAccessStatus: HostFileSystem.FullDiskAccessStatus = .unavailable

    var undoButton: UIButton!
    var deleteButton: UIButton!
    var renameButton: UIButton!
    var zipButton: UIButton!
    var historyButton: UIButton!
    var languageButton: UIButton!
    var openFolderButton: UIButton!
    var darkModeSwitch: UISwitch!
    var documentInteractionController: UIDocumentInteractionController?
    var documentPreviewURLs: [URL] = []
    var documentPreparationPending = false
    var documentPreparationGeneration = 0
    var fileInfoRequest: UUID?
    var storageRefreshTimer: Timer?
    var operationReadCoordinator: NSFileCoordinator?

    var showingPrivateTrash = false
    var historyPanel: UIView!
    var progressText: UILabel!
    var operationProgressTimer: Timer?
    var operationStartedAt: Date?
    var operationProgressMessage = ""
#if targetEnvironment(macCatalyst)
    // The operation owns its original browser/client context independently of
    // the visible panes. Navigating away must not cancel or retarget its work.
    var operationNavigationOwner: OneDriveBrowser?
    var operationDeletionReservation: CommanderLocalReservation?
    var pendingOperationNotices: [(title: String, message: String)] = []
    var operationNoticeRetryScheduled = false
    var smbMountInProgress = false
    var failedSMBLocations = Set<URL>()

    /// A late result must not replace a user's dialog, nor disappear merely
    /// because its source browser has been closed. Only immutable text is held.
    func enqueueOperationNotice(title: String, message: String) {
        pendingOperationNotices.append((title, message))
        flushOperationNotices()
    }
    func flushOperationNotices() {
        guard !pendingOperationNotices.isEmpty else { return }
        if viewIfLoaded?.window != nil, presentedViewController == nil,
           !isBeingPresented, !isBeingDismissed, !operationInProgress {
            let notice = pendingOperationNotices.removeFirst()
            showScrollableDialog(title: notice.title, message: notice.message)
        }
        guard !pendingOperationNotices.isEmpty, !operationNoticeRetryScheduled else { return }
        operationNoticeRetryScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.operationNoticeRetryScheduled = false
            self?.flushOperationNotices()
        }
    }
    var allowsOperationNavigation: Bool { operationInProgress && operationNavigationOwner != nil }
    func canNavigate(_ pane: CommanderPane) -> Bool {
        !operationInProgress || allowsOperationNavigation
    }
    func ownsForegroundOperation(_ browser: OneDriveBrowser) -> Bool {
        operationInProgress && operationNavigationOwner === browser
    }
    var canRequestIndependentLocalDeletion: Bool {
        operationInProgress && allowsOperationNavigation && operationDeletionReservation?.isValid == true &&
            activePane?.onlineNavigation == nil && activePane?.selectedKeys.isEmpty == false
    }
#endif
    var progressBar: UIProgressView!
    let progressActivity = UIActivityIndicatorView(style: .medium)
    var globalStatus: UILabel!

    func dp(_ value: CGFloat) -> CGFloat {
        return value
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        darkMode = UserDefaults.commander.bool(forKey: "dark_mode")
        restoreOperationHistory()
        let savedLanguage = UserDefaults.commander.string(forKey: "language") ?? ""
        L10n.currentLanguage = L10n.resolvedLanguage(savedLanguage.isEmpty ? (Locale.current.identifier) : savedLanguage)
        if !savedLanguage.isEmpty { L10n.saveLanguagePreference(savedLanguage) }
        theme = ThemeColors(darkMode: darkMode)
        
#if targetEnvironment(macCatalyst)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidBecomeActiveForAccessCheck),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(usbDevicesChanged),
            name: .commanderUSBDevicesChanged,
            object: nil
        )
        DesktopBridge.shared?.observeUSBDevices()
        let startupArguments = Result { try CommanderTools.launchFolderArguments(Array(ProcessInfo.processInfo.arguments.dropFirst())) }
        let parsedArguments = try? startupArguments.get()
        let argumentFailure = parsedArguments == nil ? "path_invalid" : nil
        let folders = parsedArguments ?? []
        let requestedLeft = folders.last(where: { $0.pane == .positional })?.path ?? folders.last(where: { $0.pane == .left })?.path
        let requestedRight = folders.last(where: { $0.pane == .right })?.path
        // A network preference may take arbitrarily long to resolve. Start
        // both panes on the local root without persisting that temporary view.
        let leftURL = URL(fileURLWithPath: "/", isDirectory: true)
        let rightURL = leftURL
#else
        let leftURL = restoreFolderLocation(forPane: "1") ?? mobileDocumentsURL
        let rightURL = restoreFolderLocation(forPane: "2") ?? mobileDocumentsURL
        NotificationCenter.default.addObserver(self, selector: #selector(checkSharedDownloads),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
#endif
        
        leftPane = CommanderPane(title: "1", root: FileEntry(url: leftURL, parent: nil), accent: "#1E66C1", viewController: self)
        rightPane = CommanderPane(title: "2", root: FileEntry(url: rightURL, parent: nil), accent: "#147454", viewController: self)
#if targetEnvironment(macCatalyst)
        startupPlaceholderRevisions = ["1": leftPane.navigationRevision, "2": rightPane.navigationRevision]
        activePane = requestedRight != nil && requestedLeft == nil ? rightPane : leftPane
#else
        activePane = leftPane
#endif
        
        buildLayout()
#if targetEnvironment(macCatalyst)
        let queueDirectory = desktopDataDirectory.appendingPathComponent("Transfers")
        var queueCheckpoint: ((DurableTransferQueue.Job) -> Void)?
        var queueActivityCheckpoint: ((DurableTransferQueue.Job, DurableFileCopy.Activity) -> Void)?
        var queueSourceRetainedCheckpoint: ((DurableTransferQueue.Job) -> Void)?
        var queueCompletionCheckpoint: ((DurableTransferQueue.Job) throws -> Void)?
#if DEBUG
        if CommanderRuntimeHooks.isMacUITestHost,
           let root = AppDelegate.macUITestRoot {
            let fixture = DesktopInteractionPolicy.treePath(root.appendingPathComponent("QueueControls"))
            let flag = root.appendingPathComponent("SlowQueueControls.txt")
            queueCheckpoint = { job in
                let source = DesktopInteractionPolicy.treePath(URL(fileURLWithPath: job.source))
                let targetParent = DesktopInteractionPolicy.treePath(URL(fileURLWithPath: job.destination).deletingLastPathComponent())
                if source.hasPrefix(fixture + "/"), targetParent.hasPrefix(fixture + "/"),
                   FileManager.default.fileExists(atPath: flag.path) {
                    Thread.sleep(forTimeInterval: 0.2)
                }
            }
            if ProcessInfo.processInfo.arguments.contains("--mac-parity-tree-meter") {
                let source = DesktopInteractionPolicy.treePath(root.appendingPathComponent("TreeMeterSource/Tree"))
                let destination = DesktopInteractionPolicy.treePath(root.appendingPathComponent("TreeMeterTarget/Tree"))
                let hold = root.appendingPathComponent("HoldTreeMeter.txt")
                let ready = root.appendingPathComponent("TreeMeterReady.txt")
                queueActivityCheckpoint = { job, value in
                    guard DesktopInteractionPolicy.treePath(URL(fileURLWithPath: job.source)) == source,
                          DesktopInteractionPolicy.treePath(URL(fileURLWithPath: job.destination)) == destination,
                          value.phase == .verifying, value.total == 16384, value.done == value.total,
                          FileManager.default.fileExists(atPath: hold.path),
                          !FileManager.default.fileExists(atPath: ready.path) else { return }
                    do { try Data(job.id.uuidString.utf8).write(to: ready, options: .withoutOverwriting) }
                    catch { return }
                    // Only the explicitly launched, UUID-rooted DEBUG fixture.
                    // Hold a real verified leaf, never fabricate progress/bytes.
                    let deadline = Date(timeIntervalSinceNow: 45)
                    while FileManager.default.fileExists(atPath: hold.path), Date() < deadline {
                        Thread.sleep(forTimeInterval: 0.02)
                    }
                }
            }
            if ProcessInfo.processInfo.arguments.contains("--mac-parity-move-cleanup"),
               (try? String(contentsOf: root.appendingPathComponent("Owned.scope"), encoding: .utf8)) == "Own cross-volume move cleanup fixture" {
                let left = DesktopInteractionPolicy.treePath(root.appendingPathComponent("Left/MoveTree"))
                let right = DesktopInteractionPolicy.treePath(root.appendingPathComponent("Right/MoveTree"))
                let ready = root.appendingPathComponent("MoveCleanupReady.txt")
                func matchesOwnedMove(_ job: DurableTransferQueue.Job) -> Bool {
                    let source = DesktopInteractionPolicy.treePath(URL(fileURLWithPath: job.source))
                    let destination = DesktopInteractionPolicy.treePath(URL(fileURLWithPath: job.destination))
                    return job.move == true && ((source == left && destination == right) || (source == right && destination == left))
                }
                func holdMoveCleanup(_ file: String, job: DurableTransferQueue.Job) {
                    let hold = root.appendingPathComponent(file)
                    guard matchesOwnedMove(job), FileManager.default.fileExists(atPath: hold.path) else { return }
                    do { try Data(job.id.uuidString.utf8).write(to: ready, options: .withoutOverwriting) }
                    catch { return }
                    let deadline = ProcessInfo.processInfo.systemUptime + 45
                    while FileManager.default.fileExists(atPath: hold.path), ProcessInfo.processInfo.systemUptime < deadline {
                        Thread.sleep(forTimeInterval: 0.02)
                    }
                }
                queueActivityCheckpoint = { job, value in
                    guard value.phase == .moving else { return }
                    holdMoveCleanup("HoldMoveCleanup.txt", job: job)
                }
                queueSourceRetainedCheckpoint = { job in
                    guard job.replace == true else { return }
                    holdMoveCleanup("HoldMoveCleanupAfterRetention.txt", job: job)
                }
                queueCompletionCheckpoint = { job in
                    guard job.replace == true else { return }
                    holdMoveCleanup("HoldMoveCleanupAfterEngineCommit.txt", job: job)
                }
            }
        }
#endif
        let coordinator = CommanderTransferCoordinator(limit: 2)
        transferCoordinator = coordinator
#if DEBUG
        if transferCardFixtureRoot != nil {
            cardFixtureCoordinator = coordinator
        }
#endif
        let queue = DurableTransferQueue(directory: queueDirectory, coordinator: coordinator, controlCheckpoint: queueCheckpoint,
            activityCheckpoint: queueActivityCheckpoint, sourceRetainedCheckpoint: queueSourceRetainedCheckpoint,
            completionCheckpoint: queueCompletionCheckpoint)
        transferQueue = queue
        queue.changed = { [weak self] jobs, limit, error in
            guard let self else { return }
            let shouldRefreshPanes = DurableTransferQueue.shouldRefreshPanes(previous: self.transferJobs, current: jobs)
            let previousFailed = Set(self.transferJobs.filter { $0.state == .failed }.map(\.id))
            let newFailure = jobs.first { $0.state == .failed && !previousFailed.contains($0.id) }
            let previousQueueError = self.transferStoreError
            self.transferJobs = jobs; self.transferParallelism = limit; self.transferStoreError = error
            self.transferPanel?.render(jobs, limit: limit, error: error)
            if let error, !self.operationInProgress { self.updateGlobalStatus(L10n.get(error)) }
            else if let newFailure, !self.operationInProgress {
                self.updateGlobalStatus(newFailure.errorMessage ?? L10n.get("transfer_failed"))
            }
            else if let previousQueueError, !self.operationInProgress,
                    self.globalStatus.text == L10n.get(previousQueueError) {
                self.updateGlobalStatus(L10n.get("transfer_queue"))
            }
            if shouldRefreshPanes { self.refreshAllPanes(clearSelectionIn: []) }
            var recordedCompletion = false
            var externalSynchronizationUnverified = false
            var completionFailed = false
            for job in jobs where job.state == .completed && job.historyCommitted != true {
                do {
                    guard let store = self.durableHistory else { throw CommanderHistoryStore.Failure.unavailable }
                    let operation = try DurableTransferQueue.historyOperation(job)
                    if self.historyHasPendingChanges {
                        try store.replace(history: self.operationHistory, transferIDs: self.recordedTransferIDs)
                        self.historyHasPendingChanges = false
                    }
                    self.applyDurableHistory(try store.acceptLocal(id: job.id, operation: operation))
                    self.historyStoreFailed = false
                    if job.isDeletion && job.deleteToTrash == true && job.forgetLocationAfterDeletion == true {
                        self.forgetTrashedArchiveLocation(job.source)
                    }
                    self.transferQueue?.acknowledgeHistory(job.id)
                    self.refreshAllPanes(clearSelectionIn: [])
                    recordedCompletion = true
                    externalSynchronizationUnverified = externalSynchronizationUnverified || job.externalSynchronizationUnverified == true
                } catch {
                    if !self.historyHasPendingChanges, let store = self.durableHistory, !store.unavailable,
                       let saved = try? store.snapshot() { self.applyDurableHistory(saved) }
                    self.historyStoreFailed = true
                    completionFailed = true
                    self.updateGlobalStatus(L10n.get("history_store_error"))
                }
            }
            if recordedCompletion && !completionFailed && error == nil && newFailure == nil && !self.operationInProgress {
                let remaining = jobs.filter { ![.completed, .cancelled].contains($0.state) }.count
                self.showTransferCompletion(remaining: remaining, externalSynchronizationUnverified: externalSynchronizationUnverified)
            }
            for batch in Array(self.deletionBatches.values) { batch.observe(jobs) }
        }
#if DEBUG
        if transferCardFixtureRoot != nil { installTransferCardFixture() }
        else { installCloudTransferSession(coordinator) }
#else
        installCloudTransferSession(coordinator)
#endif
        queue.refresh()
        storageRefreshTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self, !self.operationInProgress, UIApplication.shared.applicationState == .active else { return }
            self.reloadStorageLocationsBar()
        }
#endif
        if failedRestoredPaneTitles.isEmpty {
            maybeShowFirstRunHelp()
        } else {
            showRestoredFolderAccessRecovery()
        }
#if targetEnvironment(macCatalyst)
        restoreDesktopStartup(pane: leftPane, requested: requestedLeft, fallback: leftURL, argumentFailure: argumentFailure)
        restoreDesktopStartup(pane: rightPane, requested: requestedRight, fallback: HostFileSystem.downloadsDirectory,
                              argumentFailure: argumentFailure)
#endif
        recoverRenameHistory()
#if targetEnvironment(macCatalyst)
        if historyStoreFailed { updateGlobalStatus(L10n.get("history_store_error")) }
#endif
    }

    deinit {
        operationProgressTimer?.invalidate()
        storageRefreshTimer?.invalidate()
        securityScopedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
#if targetEnvironment(macCatalyst)
        cloudSetupTask?.cancel()
#endif
    }

    @objc func applicationDidBecomeActiveForAccessCheck() {
#if targetEnvironment(macCatalyst)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            self.refreshFullDiskAccessStatus(showFeedback: false)
            self.reloadStorageLocationsBar()
            if !self.operationInProgress {
                for pane in [self.leftPane, self.rightPane].compactMap({ $0 }) where
                    pane.observesCloudDirectory {
                    pane.reloadTreeKeepingExpansion()
                    pane.refreshFiles()
                }
            }
        }
#endif
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { _ in
            self.rebuildApp(status: L10n.get("ready"))
        }
    }

    func buildLayout() {
        view.overrideUserInterfaceStyle = darkMode ? .dark : .light
#if targetEnvironment(macCatalyst)
        DesktopBridge.shared?.setMainWindowDarkMode(darkMode)
#endif
        view.tintColor = .systemBlue
        self.view.subviews.forEach { $0.removeFromSuperview() }
        theme = ThemeColors(darkMode: darkMode)
        self.view.semanticContentAttribute = L10n.isRightToLeft ? .forceRightToLeft : .forceLeftToRight
        
        let portrait = self.view.bounds.height > self.view.bounds.width
        
        let rootStack = UIStackView()
        rootStack.axis = .vertical
        rootStack.alignment = .fill
        rootStack.distribution = .fill
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        
        let baseTopPadding = portrait ? dp(10) : dp(4)
        let baseBottomPadding = portrait ? dp(8) : dp(4)
        let sidePadding = portrait ? dp(10) : dp(6)
        
        self.view.backgroundColor = theme.appBackground
        self.view.addSubview(rootStack)
        
        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.topAnchor, constant: baseTopPadding),
            rootStack.bottomAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.bottomAnchor, constant: -baseBottomPadding),
            rootStack.leadingAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.leadingAnchor, constant: sidePadding),
            rootStack.trailingAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.trailingAnchor, constant: -sidePadding)
        ])

        let topBar = createTopBar()
        topBar.setContentHuggingPriority(.required, for: .vertical)
        topBar.setContentCompressionResistancePriority(.required, for: .vertical)
        rootStack.addArrangedSubview(topBar)
        rootStack.setCustomSpacing(portrait ? dp(6) : dp(3), after: topBar)

#if targetEnvironment(macCatalyst)
        let storageBar = createStorageLocationsBar()
        storageBar.setContentHuggingPriority(.required, for: .vertical)
        storageBar.setContentCompressionResistancePriority(.required, for: .vertical)
        rootStack.addArrangedSubview(storageBar)
        rootStack.setCustomSpacing(portrait ? dp(6) : dp(3), after: storageBar)
#endif

        historyPanel = UIView()
        historyPanel.layer.borderWidth = 1
        historyPanel.layer.borderColor = theme.panelBorder.cgColor
        historyPanel.layer.cornerRadius = 8
        historyPanel.backgroundColor = theme.panelBackground
        historyPanel.isHidden = !historyExpanded
        historyPanel.setContentHuggingPriority(.required, for: .vertical)
        historyPanel.setContentCompressionResistancePriority(.required, for: .vertical)
        rootStack.addArrangedSubview(historyPanel)
        rootStack.setCustomSpacing(dp(8), after: historyPanel)

        let commandersStack = UIStackView()
        commandersStack.axis = portrait ? .vertical : .horizontal
        commandersStack.distribution = .fillEqually
        commandersStack.spacing = dp(8)
        commandersStack.setContentHuggingPriority(.defaultLow, for: .vertical)
        
        commandersStack.addArrangedSubview(leftPane.createView(portrait: portrait, first: true))
        commandersStack.addArrangedSubview(rightPane.createView(portrait: portrait, first: false))
        
        rootStack.addArrangedSubview(commandersStack)
#if !targetEnvironment(macCatalyst)
        mobilePaneStack = commandersStack
        applyMobilePaneLayout()
#endif
#if targetEnvironment(macCatalyst)
        // Keep a usable file viewport before allocating extra room to either scrollable panel.
        let fileViewport = commandersStack.heightAnchor.constraint(greaterThanOrEqualToConstant: 200)
        fileViewport.priority = UILayoutPriority(755)
        fileViewport.isActive = true
        let dock = UIView(); dock.isHidden = true
        dock.accessibilityIdentifier = "TransferDock"
        transferDock = dock
        rootStack.addArrangedSubview(dock)
        let height = dock.heightAnchor.constraint(equalToConstant: defaultTransferHeight); height.priority = .defaultHigh
        transferHeight = height; height.isActive = true
        let minimum = dock.heightAnchor.constraint(greaterThanOrEqualToConstant: minimumTransferHeight)
        minimum.priority = UILayoutPriority(760)
        minimum.isActive = true
#endif

        progressText = UILabel()
        progressText.textColor = theme.secondaryText
        progressText.font = UIFont.boldSystemFont(ofSize: 13)
        progressText.numberOfLines = 0
        
        let progressContainer = UIView()
        progressActivity.removeFromSuperview()
        progressActivity.translatesAutoresizingMaskIntoConstraints = false
        progressActivity.accessibilityIdentifier = "CloudTransferProgress"
        progressContainer.addSubview(progressActivity)
        progressContainer.addSubview(progressText)
        progressText.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            progressText.topAnchor.constraint(equalTo: progressContainer.topAnchor, constant: dp(8)),
            progressText.bottomAnchor.constraint(equalTo: progressContainer.bottomAnchor, constant: -dp(3)),
            progressActivity.leadingAnchor.constraint(equalTo: progressContainer.leadingAnchor, constant: dp(4)),
            progressActivity.centerYAnchor.constraint(equalTo: progressText.centerYAnchor),
            progressText.leadingAnchor.constraint(equalTo: progressContainer.leadingAnchor, constant: dp(30)),
            progressText.trailingAnchor.constraint(equalTo: progressContainer.trailingAnchor, constant: -dp(4))
        ])
        progressContainer.setContentHuggingPriority(.required, for: .vertical)
        progressContainer.setContentCompressionResistancePriority(.required, for: .vertical)
        rootStack.addArrangedSubview(progressContainer)

        progressBar = UIProgressView(progressViewStyle: .default)
        progressBar.isHidden = true
        let pbContainer = UIView()
        pbContainer.addSubview(progressBar)
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            progressBar.topAnchor.constraint(equalTo: pbContainer.topAnchor),
            progressBar.bottomAnchor.constraint(equalTo: pbContainer.bottomAnchor),
            progressBar.leadingAnchor.constraint(equalTo: pbContainer.leadingAnchor),
            progressBar.trailingAnchor.constraint(equalTo: pbContainer.trailingAnchor),
            pbContainer.heightAnchor.constraint(equalToConstant: dp(8))
        ])
        pbContainer.setContentHuggingPriority(.required, for: .vertical)
        pbContainer.setContentCompressionResistancePriority(.required, for: .vertical)
        rootStack.addArrangedSubview(pbContainer)

        globalStatus = UILabel()
        globalStatus.textColor = theme.secondaryText
        globalStatus.font = UIFont.systemFont(ofSize: 12)
        globalStatus.text = L10n.get("ready")
        globalStatus.accessibilityIdentifier = "GlobalStatus"
        
        let statusContainer = UIView()
        let statusRow = UIStackView(arrangedSubviews: [globalStatus])
        statusRow.alignment = .center
        statusRow.spacing = dp(8)
#if targetEnvironment(macCatalyst)
        let cancelPreparation = miniButton(label: L10n.get("cancel"))
        cancelPreparation.accessibilityIdentifier = "CancelFilePreparation"
        cancelPreparation.setContentCompressionResistancePriority(.required, for: .horizontal)
        cancelPreparation.addTarget(self, action: #selector(cancelPendingFilePreparation), for: .touchUpInside)
        cancelPreparation.isHidden = pendingFilePreparation == nil
        statusRow.addArrangedSubview(cancelPreparation)
        cancelFilePreparationButton = cancelPreparation
#endif
        statusContainer.addSubview(statusRow)
        statusRow.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            statusRow.topAnchor.constraint(equalTo: statusContainer.topAnchor, constant: dp(6)),
            statusRow.bottomAnchor.constraint(equalTo: statusContainer.bottomAnchor),
            statusRow.leadingAnchor.constraint(equalTo: statusContainer.leadingAnchor, constant: dp(4)),
            statusRow.trailingAnchor.constraint(equalTo: statusContainer.trailingAnchor, constant: -dp(4))
        ])
        statusContainer.setContentHuggingPriority(.required, for: .vertical)
        statusContainer.setContentCompressionResistancePriority(.required, for: .vertical)
        rootStack.addArrangedSubview(statusContainer)
        rebuildHistoryPanel()
    }

    func createTopBar() -> UIView {
        let landscape = view.bounds.width > view.bounds.height
        let topBar = UIStackView()
        topBar.axis = .vertical
        topBar.alignment = .fill
        topBar.spacing = 4
        topBar.layer.borderWidth = 1
        topBar.layer.borderColor = theme.panelBorder.cgColor
        topBar.layer.cornerRadius = 12
        topBar.backgroundColor = theme.headerBackground
        topBar.isLayoutMarginsRelativeArrangement = true
        topBar.layoutMargins = UIEdgeInsets(top: 4, left: 6, bottom: 6, right: 6)

        let title = UILabel()
        title.text = L10n.get("app_name")
        title.textColor = theme.headerText
        title.font = UIFont.boldSystemFont(ofSize: landscape ? 14 : 17)
#if targetEnvironment(macCatalyst)
        title.font = .systemFont(ofSize: 17, weight: .semibold)
#endif
        title.adjustsFontSizeToFitWidth = true
        title.minimumScaleFactor = 0.7
        let titleRow = UIStackView(arrangedSubviews: [title])
        titleRow.axis = .horizontal
        titleRow.alignment = .center
        titleRow.spacing = 4
#if targetEnvironment(macCatalyst)
        titleRow.spacing = 12
        topBar.layoutMargins = UIEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        topBar.spacing = 8
#endif
        titleRow.accessibilityIdentifier = "TitleToolbar"
        topBar.addArrangedSubview(titleRow)

        undoButton = miniButton(label: L10n.get("undo"))
        undoButton.accessibilityIdentifier = "UndoButton"
        tintButton(button: undoButton, lightFill: "#D8EAFF", lightStroke: "#4F96E8", lightText: "#073E7D", darkFill: "#123A66", darkStroke: "#3B82F6", darkText: "#E6F2FF")
        undoButton.addTarget(self, action: #selector(undoLastOperation), for: .touchUpInside)

        deleteButton = miniButton(label: L10n.get("delete_button"))
        deleteButton.accessibilityIdentifier = "DeleteButton"
        tintButton(button: deleteButton, lightFill: "#FFE4E0", lightStroke: "#E88778", lightText: "#7A2017", darkFill: "#51231F", darkStroke: "#C24131", darkText: "#FFECE8")
        deleteButton.addTarget(self, action: #selector(confirmDeleteSelection), for: .touchUpInside)

        renameButton = miniButton(label: L10n.get("rename_button"))
        renameButton.accessibilityIdentifier = "RenameButton"
        tintButton(button: renameButton, lightFill: "#E8F1FF", lightStroke: "#78A9E8", lightText: "#174A7E", darkFill: "#1F344D", darkStroke: "#4F7FAF", darkText: "#E8F2FF")
        renameButton.addTarget(self, action: #selector(showRenameDialog), for: .touchUpInside)

        let operationButton = miniButton(label: moveMode ? L10n.get("operation_mode_move") : L10n.get("operation_mode_copy"))
        operationButton.accessibilityIdentifier = "OperationButton"
        operationButton.isSelected = moveMode
        operationButton.accessibilityValue = moveMode ? L10n.get("operation_mode_move") : L10n.get("operation_mode_copy")
        if moveMode {
            operationButton.accessibilityTraits.insert(.selected)
        }
        tintButton(button: operationButton, lightFill: "#E9F8EF", lightStroke: "#91D5A7", lightText: "#1F6B3A", darkFill: "#173F2A", darkStroke: "#2D8A50", darkText: "#DDFBE8")
        operationButton.addTarget(self, action: #selector(toggleOperationMode(_:)), for: .touchUpInside)

        historyButton = miniButton(label: historyExpanded ? L10n.get("history_close") : L10n.get("history_open"))
        historyButton.accessibilityIdentifier = "HistoryButton"
        tintButton(button: historyButton, lightFill: "#EEF2F7", lightStroke: "#A7B3C4", lightText: "#314154", darkFill: "#263142", darkStroke: "#4B5E76", darkText: "#EFF5FF")
        historyButton.addTarget(self, action: #selector(toggleHistory), for: .touchUpInside)

        zipButton = miniButton(label: L10n.get("zip"))
        zipButton.accessibilityIdentifier = "ZipButton"
        tintButton(button: zipButton, lightFill: "#FFF4D8", lightStroke: "#E8B84C", lightText: "#71500C", darkFill: "#4B3514", darkStroke: "#8A6425", darkText: "#FFE9B0")
        zipButton.addTarget(self, action: #selector(createZipFromCurrentSelection), for: .touchUpInside)

        let themeButton = miniButton(label: darkMode ? L10n.get("light") : L10n.get("dark"))
        themeButton.accessibilityIdentifier = "ThemeButton"
        tintButton(button: themeButton, lightFill: "#F1F4F8", lightStroke: "#BCC8D6", lightText: "#26384E", darkFill: "#2B3442", darkStroke: "#56657A", darkText: "#F4F7FB")
        themeButton.addTarget(self, action: #selector(toggleDarkModeFromTap), for: .touchUpInside)

        let helpButton = miniButton(label: L10n.get("help"))
        helpButton.accessibilityIdentifier = "HelpButton"
        helpButton.addTarget(self, action: #selector(showHelpDialog), for: .touchUpInside)
        let legalButton = miniButton(label: L10n.get("legal_short"))
        legalButton.accessibilityIdentifier = "LegalButton"
        legalButton.addTarget(self, action: #selector(showLegalDialog), for: .touchUpInside)
        languageButton = miniButton(label: L10n.get("language"))
        languageButton.accessibilityIdentifier = "LanguageButton"
        languageButton.addTarget(self, action: #selector(showLanguageDialog), for: .touchUpInside)

#if targetEnvironment(macCatalyst)
        let modeRow = UIStackView()
        modeRow.axis = .horizontal
        modeRow.alignment = .center
        modeRow.spacing = 6
        for text in [L10n.get("copy"), L10n.get("move")] {
            let label = UILabel()
            label.text = text
            label.font = .systemFont(ofSize: 13)
            label.textColor = theme.primaryText
            modeRow.addArrangedSubview(label)
        }
        let modeSwitch = UISwitch()
        modeSwitch.isOn = moveMode
        modeSwitch.onTintColor = UIColor(hex: "#238465")
        modeSwitch.accessibilityIdentifier = "OperationModeSwitch"
        modeSwitch.accessibilityLabel = "\(L10n.get("copy")) / \(L10n.get("move"))"
        modeSwitch.addAction(UIAction { [weak self, weak modeSwitch] _ in
            guard let self, let modeSwitch else { return }
            self.moveMode = modeSwitch.isOn
            self.updateGlobalStatus(L10n.get(self.moveMode ? "operation_mode_move_active" : "operation_mode_copy_active"))
        }, for: .valueChanged)
        modeRow.insertArrangedSubview(modeSwitch, at: 1)
        titleRow.addArrangedSubview(modeRow)
        let headerButtons = [helpButton]
#else
        let headerButtons = [helpButton, legalButton, languageButton!]
#endif
        for button in headerButtons {
            button.constraints.filter { $0.firstAttribute == .height }.forEach { $0.isActive = false }
            button.titleLabel?.font = .systemFont(ofSize: 10)
#if targetEnvironment(macCatalyst)
            button.titleLabel?.font = .systemFont(ofSize: 12)
#endif
            button.titleLabel?.numberOfLines = 1
            button.contentEdgeInsets = UIEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
            button.heightAnchor.constraint(equalToConstant: 28).isActive = true
            button.setContentHuggingPriority(.required, for: .horizontal)
            titleRow.addArrangedSubview(button)
        }
#if targetEnvironment(macCatalyst)
        func applyTopBarIcon(_ button: UIButton, symbol: String) {
            let config = UIImage.SymbolConfiguration(pointSize: 11, weight: .medium)
            if let image = UIImage(systemName: symbol, withConfiguration: config) {
                button.setImage(image, for: .normal)
                button.tintColor = theme.buttonText
                button.imageEdgeInsets = UIEdgeInsets(top: 0, left: -3, bottom: 0, right: 3)
            }
        }
        applyTopBarIcon(helpButton, symbol: "questionmark.circle")
        openFolderButton = miniButton(label: L10n.get("drives"))
        let settingsButton = miniButton(label: L10n.get("location_settings"))
        applyTopBarIcon(settingsButton, symbol: "slider.horizontal.3")
        settingsButton.accessibilityIdentifier = "LocationSettingsButton"
        settingsButton.addTarget(self, action: #selector(showLocationSettings), for: .touchUpInside)
        titleRow.addArrangedSubview(settingsButton)
        let transfersButton = miniButton(label: L10n.get("transfer_queue"))
        applyTopBarIcon(transfersButton, symbol: "arrow.up.arrow.down.circle")
        transfersButton.accessibilityIdentifier = "TransferQueueButton"
        transfersButton.addTarget(self, action: #selector(toggleTransferQueue), for: .touchUpInside)
        titleRow.addArrangedSubview(transfersButton)
        let connectionsButton = miniButton(label: L10n.get("connections"))
        applyTopBarIcon(connectionsButton, symbol: "externaldrive.connected.to.line.below")
        connectionsButton.accessibilityIdentifier = "DesktopAction-connections"
        connectionsButton.addTarget(self, action: #selector(showConnections), for: .touchUpInside)
        titleRow.addArrangedSubview(connectionsButton)
#else
        openFolderButton = miniButton(label: L10n.get("mobile_places"))
        openFolderButton.accessibilityLabel = L10n.get("media_locations")
#endif
        openFolderButton.accessibilityIdentifier = "OpenFolderButton"
        tintButton(button: openFolderButton, lightFill: "#EAF7FF", lightStroke: "#70AFD1", lightText: "#164B68", darkFill: "#153747", darkStroke: "#4388A8", darkText: "#E3F6FF")
        openFolderButton.addTarget(self, action: #selector(showComputerLocations), for: .touchUpInside)

#if !targetEnvironment(macCatalyst)
        let sourceButtons = UIStackView()
        sourceButtons.distribution = .fillEqually
        sourceButtons.spacing = dp(4)
        let sources: [StorageSourcesController.Source] = [.files, .photos, .videos, .music]
        for source in sources {
            let title = L10n.get(source.rawValue)
            let button = miniButton(label: title)
            button.accessibilityIdentifier = "StorageShortcut-\(source.rawValue)"
            button.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
            button.titleLabel?.numberOfLines = 2
            button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            button.addAction(UIAction { [weak self] _ in self?.openMobileSource(source) }, for: .touchUpInside)
            sourceButtons.addArrangedSubview(button)
        }
        topBar.addArrangedSubview(sourceButtons)
        let toolbar = CompactActionToolbar(buttons: [openFolderButton, undoButton, deleteButton, renameButton,
            operationButton, historyButton, zipButton, themeButton])
        toolbar.accessibilityIdentifier = "ActionToolbar"
        topBar.addArrangedSubview(toolbar)
#endif
#if targetEnvironment(macCatalyst)
        let moreActions: [(String, Selector)] = [
            ("new_item", #selector(showNewItemMenu)), ("extract_archive", #selector(extractSelection)),
            ("preview", #selector(previewSelectedEntry)), ("toggle_hidden", #selector(toggleHiddenFiles)),
            ("commander_tools", #selector(showCommanderToolsMenu)),
            ("commander_search_button", #selector(showCommanderSearch))]
        let extraButtons = moreActions.map { key, action -> UIButton in
            let button = miniButton(label: L10n.get(key))
            button.accessibilityIdentifier = "DesktopAction-\(key)"
            if key == "commander_search_button" { button.accessibilityIdentifier = "CommanderSearchButton" }
            button.addTarget(self, action: action, for: .touchUpInside)
            if key == "extract_archive" { extractActionButton = button }
            if key == "toggle_hidden" { hiddenActionButton = button }
            return button
        }
        let toolbar = CompactActionToolbar(buttons: [renameButton, extraButtons[0], deleteButton, zipButton,
            extraButtons[1], extraButtons[2], undoButton, historyButton, extraButtons[5], extraButtons[4], extraButtons[3]])
        tintButton(button: extraButtons[4], lightFill: "#e9f8ef", lightStroke: "#147454", lightText: "#147454",
            darkFill: "#173f2a", darkStroke: "#79dcb9", darkText: "#79dcb9")
        for button in [renameButton, extraButtons[2], extraButtons[5]].compactMap({ $0 }) {
            tintButton(button: button, lightFill: "#e8f1ff", lightStroke: "#185bb5", lightText: "#185bb5",
                darkFill: "#1f344d", darkStroke: "#88baff", darkText: "#88baff")
        }
        tintButton(button: extraButtons[0], lightFill: "#e9f8ef", lightStroke: "#147454", lightText: "#147454",
            darkFill: "#173f2a", darkStroke: "#79dcb9", darkText: "#79dcb9")
        for button in [zipButton, extraButtons[1], undoButton].compactMap({ $0 }) {
            tintButton(button: button, lightFill: "#fff4d8", lightStroke: "#946400", lightText: "#946400",
                darkFill: "#4b3514", darkStroke: "#e3b65d", darkText: "#e3b65d")
        }
        toolbar.accessibilityIdentifier = "ActionToolbar"
        desktopActionToolbar = toolbar
        topBar.addArrangedSubview(toolbar)
        updateDesktopActions()
#endif
        return topBar
    }

    func updateDesktopActions() {
#if targetEnvironment(macCatalyst)
        if !operationInProgress { desktopActionToolbar?.setOperationRestriction(active: false, allowed: nil) }
        let local = activePane?.onlineNavigation == nil
        for button in [renameButton, deleteButton] { button?.isEnabled = (local || activePane?.onlineBrowser?.hasSelection == true) && !operationInProgress }
        zipButton?.isEnabled = (local || activePane?.onlineBrowser?.hasSelection == true) && !operationInProgress
#endif
        let selected = activePane?.selectedEntries() ?? []
        let archiveContext = activePane?.currentDirectory.isZipEntry() == true || activePane?.currentDirectory.isZipArchive() == true
        var showsExtraction = DesktopInteractionPolicy.showsExtraction(archiveContext: archiveContext,
            selectedArchives: selected.map { $0.isZipArchive() || $0.isZipEntry() })
#if targetEnvironment(macCatalyst)
        if let browser = activePane?.onlineBrowser { showsExtraction = browser.hasSelectedArchives }
#endif
        extractActionButton?.isHidden = !showsExtraction
        extractActionButton?.isEnabled = !operationInProgress && showsExtraction
        desktopActionToolbar?.setNeedsLayout()
        let hidden = UserDefaults.commander.bool(forKey: "show_hidden_files")
        hiddenActionButton?.setImage(UIImage(systemName: hidden ? "checkmark.square.fill" : "square"), for: .normal)
        hiddenActionButton?.isSelected = hidden
        hiddenActionButton?.accessibilityValue = L10n.get(hidden ? "hidden_visible" : "hidden_hidden")
#if targetEnvironment(macCatalyst)
        updateActiveLocationHighlight()
        if operationInProgress {
            desktopActionToolbar?.setOperationRestriction(active: true, allowed: canRequestIndependentLocalDeletion ? deleteButton : nil)
        }
#endif
    }

    var isEditingFileText: Bool {
        func editingText(in view: UIView) -> Bool {
            if let field = view as? UITextField, field.isEditing { return true }
            if view.isFirstResponder && view is UITextInput { return true }
            return view.subviews.contains { editingText(in: $0) }
        }
        return viewIfLoaded?.window.map { editingText(in: $0) } ?? false
    }

    override var keyCommands: [UIKeyCommand]? {
#if targetEnvironment(macCatalyst)
        if windowClosePending || cloudWizard != nil || settingsPanel != nil { return [] }
        if let helpPanel, helpPanel.ownsKeyboardFocus {
            guard helpPanel.presentedViewController == nil, presentedViewController == nil else { return [] }
            let close = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [],
                                     action: #selector(closeHelpForKeyboard))
            close.wantsPriorityOverSystemBehavior = true
            return [close]
        }
        if transferPanel?.isFirstResponder == true { return [] }
#endif
        if presentedViewController != nil { return [] }
#if targetEnvironment(macCatalyst)
        if operationInProgress && !allowsOperationNavigation { return [] }
#else
        if operationInProgress { return [] }
#endif
        // Do not intercept Return, Delete, Cmd-C/V or Space while the user
        // edits a destination path (or a text field in a presented dialog).
        if isEditingFileText { return super.keyCommands }
        let command: UIKeyModifierFlags = .command
        func key(_ title: String, _ input: String, _ modifiers: UIKeyModifierFlags, _ action: Selector) -> UIKeyCommand {
            let result = UIKeyCommand(
                title: title,
                action: action,
                input: input,
                modifierFlags: modifiers,
                discoverabilityTitle: title
            )
            result.wantsPriorityOverSystemBehavior = true
            return result
        }
#if targetEnvironment(macCatalyst)
        if operationInProgress {
            var commands = [
                key(L10n.get("go_to_folder"), "l", command, #selector(showGoToFolderDialog)),
                key(L10n.get("go_to_folder"), "g", [command, .shift], #selector(showGoToFolderDialog)),
                key(L10n.get("back"), "[", command, #selector(navigateBack)),
                key(L10n.get("forward"), "]", command, #selector(navigateForward)),
                key(L10n.get("back"), UIKeyCommand.inputLeftArrow, .alternate, #selector(navigateBack)),
                key(L10n.get("forward"), UIKeyCommand.inputRightArrow, .alternate, #selector(navigateForward)),
                key(L10n.get("parent_folder"), UIKeyCommand.inputUpArrow, .alternate, #selector(navigateUp)),
                key(L10n.get("parent_folder"), UIKeyCommand.inputUpArrow, command, #selector(navigateUp)),
                key(L10n.get("refresh"), "r", command, #selector(refreshDisplayedPanes)),
                key(L10n.get("switch_pane"), "\t", [], #selector(switchActivePane)),
                key(L10n.get("location_settings"), ",", command, #selector(showLocationSettings)),
                key(L10n.get("help"), UIKeyCommand.f1, [], #selector(showHelpDialog))
            ]
            if canRequestIndependentLocalDeletion {
                commands.append(key(L10n.get("delete_button"), UIKeyCommand.inputDelete, [], #selector(confirmDeleteSelection)))
            }
            return commands
        }
#endif
        var commands = [
            key(L10n.get("copy"), "c", command, #selector(copySelectionToClipboard)),
            key(L10n.get("cut"), "x", command, #selector(cutSelectionToClipboard)),
            key(L10n.get("paste"), "v", command, #selector(pasteClipboard)),
            key(L10n.get("select_all"), "a", command, #selector(selectAllInActivePane)),
            key(L10n.get("commander_search"), "f", command, #selector(showCommanderSearch)),
            key(L10n.get("commander_compare"), "c", [command, .alternate], #selector(showCommanderCompare)),
            key(L10n.get("commander_rename"), "m", [command, .shift], #selector(showCommanderRename)),
            key(L10n.get("undo"), "z", command, #selector(undoLastOperation)),
            key(L10n.get("refresh"), "r", command, #selector(refreshDisplayedPanes)),
            key(L10n.get("new_folder"), "n", [command, .shift], #selector(createFolder)),
            key(L10n.get("new_file"), "n", [command, .alternate], #selector(createFile)),
            key(L10n.get("toggle_hidden"), ".", [command, .shift], #selector(toggleHiddenFiles)),
            key(L10n.get("delete_button"), UIKeyCommand.inputDelete, [], #selector(confirmDeleteSelection))
        ]
#if targetEnvironment(macCatalyst)
        commands.append(key(L10n.get("delete_button"), UIKeyCommand.inputDelete, .shift, #selector(askForPermanentDelete)))
        let fileArrows = [
            UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(selectPreviousFile)),
            UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(selectNextFile))
        ]
        fileArrows.forEach { $0.wantsPriorityOverSystemBehavior = true }
        commands.append(contentsOf: fileArrows)
        commands.append(contentsOf: [
            key(L10n.get("rename_button"), UIKeyCommand.f2, [], #selector(showRenameDialog)),
            key(L10n.get("copy"), UIKeyCommand.f5, [], #selector(copyToOtherPane)),
            key(L10n.get("move"), UIKeyCommand.f6, [], #selector(moveToOtherPane)),
            key(L10n.get("open"), "o", command, #selector(openSelectedEntry)),
            key(L10n.get("open"), UIKeyCommand.inputDownArrow, command, #selector(openSelectedEntry)),
            key(L10n.get("preview"), " ", [], #selector(previewSelectedEntry)),
            key(L10n.get("preview"), "y", command, #selector(previewSelectedEntry)),
            key(L10n.get("open"), "\r", [], #selector(openSelectedEntry)),
            key(L10n.get("help"), UIKeyCommand.f1, [], #selector(showHelpDialog)),
            key(L10n.get("location_settings"), ",", command, #selector(showLocationSettings)),
            key(L10n.get("transfer_queue"), "t", [command, .shift], #selector(focusTransferQueue)),
            key(L10n.get("duplicate"), "d", command, #selector(duplicateSelection)),
            key(L10n.get("file_info"), "i", command, #selector(showFileInfo)),
            key(L10n.get("move_to_trash"), UIKeyCommand.inputDelete, command, #selector(moveSelectionToTrash)),
            key(L10n.get("go_to_folder"), "g", [command, .shift], #selector(showGoToFolderDialog)),
            key(L10n.get("go_to_folder"), "l", command, #selector(showGoToFolderDialog)),
            key(L10n.get("connect_to_server"), "k", command, #selector(showConnectToServerDialog)),
            key(L10n.get("back"), "[", command, #selector(navigateBack)),
            key(L10n.get("forward"), "]", command, #selector(navigateForward)),
            key(L10n.get("back"), UIKeyCommand.inputLeftArrow, .alternate, #selector(navigateBack)),
            key(L10n.get("forward"), UIKeyCommand.inputRightArrow, .alternate, #selector(navigateForward)),
            key(L10n.get("parent_folder"), UIKeyCommand.inputUpArrow, .alternate, #selector(navigateUp)),
            key(L10n.get("parent_folder"), UIKeyCommand.inputUpArrow, command, #selector(navigateUp)),
            key(L10n.get("computer_root"), "c", [command, .shift], #selector(openComputerRoot)),
            key(L10n.get("home_folder"), "h", [command, .shift], #selector(openHomeFolder)),
            key(L10n.get("desktop_folder"), "d", [command, .shift], #selector(openDesktopFolder)),
            key(L10n.get("documents_folder"), "o", [command, .shift], #selector(openDocumentsFolder)),
            key(L10n.get("downloads_folder"), "l", [command, .alternate], #selector(openDownloadsFolder)),
            key(L10n.get("switch_pane"), "\t", [], #selector(switchActivePane)),
            key(L10n.get("tab_new"), "t", command, #selector(openNewPaneTab)),
            key(L10n.get("tab_previous"), "[", [command, .shift], #selector(selectPreviousPaneTab)),
            key(L10n.get("tab_next"), "]", [command, .shift], #selector(selectNextPaneTab)),
            key(L10n.get(pendingFilePreparation == nil ? "clear_selection" : "cancel"), UIKeyCommand.inputEscape, [], #selector(clearSelection))
        ])
        if activePane?.tabState.canCloseActiveTab == true {
            commands.append(key(L10n.get("tab_close"), "w", command, #selector(closeActivePaneTab)))
        }
#else
        commands.append(contentsOf: [
            key(L10n.get("open"), "\r", [], #selector(openSelectedEntry)),
            key(L10n.get("preview"), " ", [], #selector(previewSelectedEntry))
        ])
#endif
#if DEBUG && targetEnvironment(macCatalyst)
        if CommanderRuntimeHooks.isMacUITestHost,
           ProcessInfo.processInfo.arguments.contains("--mac-parity-history-commit"), AppDelegate.macUITestRoot != nil {
            commands.append(key("History acceptance", "g", [command, .alternate, .shift], #selector(commitHistoryAcceptanceFixture)))
        }
#endif
        return commands
    }

    @objc func toggleDarkMode(_ sender: UISwitch) {
        self.darkMode = sender.isOn
        UserDefaults.commander.set(darkMode, forKey: "dark_mode")
        rebuildApp(status: darkMode ? L10n.get("dark_mode_active") : L10n.get("light_mode_active"))
    }

    @objc func toggleDarkModeFromTap() {
        self.darkMode = !self.darkMode
        UserDefaults.commander.set(darkMode, forKey: "dark_mode")
        rebuildApp(status: darkMode ? L10n.get("dark_mode_active") : L10n.get("light_mode_active"))
    }
    
    @objc func toggleHistory() {
        historyExpanded = !historyExpanded
        if !historyExpanded { historyPreviewScroll?.cancelPreviews() }
        historyPanel.isHidden = !historyExpanded
        if historyExpanded { historyPage = 0; rebuildHistoryPanel() }
        historyButton.setTitle(historyExpanded ? L10n.get("history_close") : L10n.get("history_open"), for: .normal)
        historyButton.superview?.invalidateIntrinsicContentSize()
        historyButton.superview?.setNeedsLayout()
    }

    func miniButton(label: String) -> UIButton {
#if targetEnvironment(macCatalyst)
        let button = UIButton(type: .custom)
#else
        let button = UIButton(type: .system)
#endif
        button.setTitle(label, for: .normal)
        button.titleLabel?.font = UIFont.systemFont(ofSize: 14)
        button.titleLabel?.numberOfLines = 0
        button.titleLabel?.textAlignment = .center
        button.layer.cornerRadius = 8
        button.layer.borderWidth = 1
        button.backgroundColor = theme.buttonBackground
        button.layer.borderColor = theme.buttonBorder.cgColor
        button.setTitleColor(theme.buttonText, for: .normal)
        button.contentEdgeInsets = UIEdgeInsets(top: 0, left: dp(10), bottom: 0, right: dp(10))
        button.translatesAutoresizingMaskIntoConstraints = false
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: dp(44)).isActive = true
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }
    
    func makeSecondaryPortraitButton(button: UIButton) {
        button.titleLabel?.font = UIFont.systemFont(ofSize: 11)
        button.contentEdgeInsets = UIEdgeInsets(top: 0, left: dp(8), bottom: 0, right: dp(8))
    }
    
    func makeLandscapeButton(button: UIButton) {
        button.titleLabel?.font = UIFont.systemFont(ofSize: 10)
        button.contentEdgeInsets = UIEdgeInsets(top: 0, left: dp(6), bottom: 0, right: dp(6))
        button.constraints.first(where: { $0.firstAttribute == .height })?.constant = dp(28)
    }

    func makeLowPriorityButton(button: UIButton) {
        button.titleLabel?.font = UIFont.systemFont(ofSize: 9)
        button.contentEdgeInsets = UIEdgeInsets(top: 0, left: dp(5), bottom: 0, right: dp(5))
        button.constraints.first(where: { $0.firstAttribute == .height })?.constant = dp(26)
    }

    func tintButton(button: UIButton, lightFill: String, lightStroke: String, lightText: String, darkFill: String, darkStroke: String, darkText: String) {
        let fill = darkMode ? darkFill : lightFill
        let stroke = darkMode ? darkStroke : lightStroke
        let text = darkMode ? darkText : lightText
        
        button.backgroundColor = UIColor(hex: fill)
        button.layer.borderColor = UIColor(hex: stroke).cgColor
        button.setTitleColor(UIColor(hex: text), for: .normal)
    }
}

extension UIColor {
    convenience init(hex: String) {
        var cString:String = hex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if (cString.hasPrefix("#")) {
            cString.remove(at: cString.startIndex)
        }
        var rgbValue:UInt64 = 0
        Scanner(string: cString).scanHexInt64(&rgbValue)
        self.init(
            red: CGFloat((rgbValue & 0xFF0000) >> 16) / 255.0,
            green: CGFloat((rgbValue & 0x00FF00) >> 8) / 255.0,
            blue: CGFloat(rgbValue & 0x0000FF) / 255.0,
            alpha: CGFloat(1.0)
        )
    }
}
