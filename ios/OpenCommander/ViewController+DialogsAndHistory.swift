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
    
    func showScrollableDialog(title: String, message: String, actionTitle: String? = nil,
                              actionIdentifier: String = "FileInfoCalculateSize", dismissTitle: String? = nil,
                              update: ((@escaping (String?) -> Void) -> (() -> Void)?)? = nil,
                              onDismiss: (() -> Void)? = nil, action: (() -> Void)? = nil) {
        let vc = CommanderInformationController()
        vc.view.backgroundColor = theme.appBackground
        
        let navBar = UINavigationBar()
        navBar.translatesAutoresizingMaskIntoConstraints = false
        navBar.barTintColor = theme.columnHeaderBackground
        navBar.titleTextAttributes = [.foregroundColor: theme.primaryText]
        let navItem = UINavigationItem(title: title)
        let doneTitle = dismissTitle ?? L10n.get("ok")
        if let onDismiss {
            navItem.rightBarButtonItem = UIBarButtonItem(title: doneTitle, primaryAction: UIAction { [weak vc] _ in
                vc?.dismiss(animated: true, completion: onDismiss)
            })
        } else {
            navItem.rightBarButtonItem = UIBarButtonItem(title: doneTitle, style: .done, target: self, action: #selector(dismissModal))
        }
        navItem.rightBarButtonItem?.accessibilityIdentifier = "InformationDismiss"
        navBar.items = [navItem]
        
        let textView = UITextView()
        textView.accessibilityIdentifier = "InformationContent"
        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.text = message
        textView.font = UIFont.systemFont(ofSize: 13)
        textView.isEditable = false
        textView.backgroundColor = .clear
        textView.textColor = theme.primaryText
        if let actionTitle {
            if let update {
                let recalculate = { [weak vc, weak navItem, weak textView] in
                    guard let vc, let button = navItem?.leftBarButtonItem, let textView, button.isEnabled else { return }
                    button.isEnabled = false
                    button.accessibilityTraits.insert(.notEnabled)
                    textView.text = message + "\n\n" + L10n.get("file_info_loading")
                    vc.cancelContentUpdate = update { [weak vc, weak button, weak textView] result in
                        guard let vc, vc.presentingViewController != nil, !vc.isBeingDismissed else { return }
                        vc.cancelContentUpdate = nil
                        textView?.text = result ?? (message + "\n\n" + L10n.get("file_info_timeout"))
                        button?.isEnabled = true
                        button?.accessibilityTraits.remove(.notEnabled)
                    }
                }
                let calculate = UIBarButtonItem(title: actionTitle, primaryAction: UIAction { _ in recalculate() })
                navItem.leftBarButtonItem = calculate
                if actionIdentifier == "FileInfoCalculateSize", let dismiss = navItem.rightBarButtonItem {
                    vc.enableFolderSizeKeyboardActions(calculate: calculate, dismiss: dismiss, action: recalculate)
                }
            } else if let action {
                navItem.leftBarButtonItem = UIBarButtonItem(title: actionTitle, primaryAction: UIAction { [weak vc] _ in
                    vc?.dismiss(animated: true, completion: action)
                })
            }
            navItem.leftBarButtonItem?.accessibilityIdentifier = actionIdentifier
        }
        
        vc.view.addSubview(navBar)
        vc.view.addSubview(textView)
        
        NSLayoutConstraint.activate([
            navBar.topAnchor.constraint(equalTo: vc.view.topAnchor),
            navBar.leadingAnchor.constraint(equalTo: vc.view.leadingAnchor),
            navBar.trailingAnchor.constraint(equalTo: vc.view.trailingAnchor),
            
            textView.topAnchor.constraint(equalTo: navBar.bottomAnchor, constant: 8),
            textView.bottomAnchor.constraint(equalTo: vc.view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
            textView.leadingAnchor.constraint(equalTo: vc.view.safeAreaLayoutGuide.leadingAnchor, constant: 15),
            textView.trailingAnchor.constraint(equalTo: vc.view.safeAreaLayoutGuide.trailingAnchor, constant: -15)
        ])
        
        self.present(vc, animated: true)
    }
    
    @objc func dismissModal() {
        self.presentedViewController?.dismiss(animated: true)
    }

    @objc func showLegalDialog() {
        showScrollableDialog(title: L10n.get("legal_title"), message: L10n.get("legal_message_full_clean"))
    }
    
    @objc func showHelpDialog() {
#if targetEnvironment(macCatalyst)
        guard presentedViewController == nil else { return }
        if let helpPanel {
            view.bringSubviewToFront(helpPanel.view)
            helpPanel.focusKeyboard()
            return
        }
        let german = L10n.currentLanguage.hasPrefix("de")
        let quickStart = german
            ? "1. Öffne links die Quelle und rechts das Ziel. Klicke auf einen Ort, um ihn im aktiven Dateibereich zu öffnen.\n2. Wähle die Dateien aus. Kopiere sie mit F5 oder mit ⌘C und ⌘V. Zum Verschieben kannst du F6 verwenden. Beim Ziehen ins andere Fenster ist der dort geöffnete Ordner das Ziel. Halte ⇧ gedrückt, um direkt auf einen Unterordner in der Liste oder im Baum abzulegen.\n3. Unter Übertragungen siehst du Fortschritt und ausstehende Aufträge. In der Historie findest du abgeschlossene Aktionen und «Rückgängig», sofern die Aktion rückgängig gemacht werden kann.\n\nFür ein NAS oder ein Online-Konto öffne Verbindungen › Neue Verbindung. Mit F1 öffnest du dieses Handbuch. Die Suche im Handbuch findest du oben im Hilfefenster."
            : "1. Open the source on the left and the destination on the right. Click a location to open it in the active pane.\n2. Select the files. Copy them with F5 or ⌘C followed by ⌘V. Use F6 to move them. Dragging to the other pane targets its open folder. Hold Shift to drop directly onto a subfolder in the list or tree.\n3. Open Transfers to see progress and pending work. History shows completed actions and offers Undo where supported.\n\nFor a NAS or online account, open Connections › New Connection. Press F1 to open this handbook. The search control is at the top of the Help panel."
        let chapters = [
            CommanderHandbook.Chapter(id: "anfang", title: german ? "Schnellstart" : "Quick start", text: quickStart + "\n\n" + L10n.get("help_desktop_parity") + "\n\n" + L10n.get("help_external_drop")),
            .init(id: "papierkorb", title: L10n.get("trash"), text: german
                ? "Mit Löschen wählst du den Papierkorb oder endgültiges Löschen. Umschalt + Löschen öffnet die endgültige Löschung mit Sicherheitsabfrage. Diese lässt sich nicht rückgängig machen. Auf Laufwerken mit eindeutiger Kennung kannst du deine Wahl vormerken.\n\nUnter Orte › Papierkorb findest du erreichbare Einträge aus der Historie. Wähle einen Eintrag zum Wiederherstellen oder endgültigen Löschen. Leeren betrifft nur die angezeigten Einträge. Für Cloud-Dateien gilt der Papierkorb des Anbieters.\n\nDatenträger bereinigen entfernt erst nach Bestätigung geprüfte, leere Hilfsordner abgeschlossener Löschaufträge. Vorhandene Wiederherstellungsdaten bleiben erhalten."
                : "Delete lets you choose Trash or permanent deletion. Shift + Delete opens permanent deletion with confirmation. This cannot be undone. You can remember your choice on drives with a unique identifier.\n\nPlaces › Trash shows reachable items from History. Select an item to restore or permanently delete it. Empty affects only listed items. Cloud files use the provider’s trash.\n\nClean up drive removes only verified empty support folders of completed deletion jobs after confirmation. Existing recovery data is preserved."),
            .init(id: "tastatur", title: L10n.get("keyboard_shortcuts"), text: macKeyboardShortcutsHelp() + "\n\n" + L10n.get("commander_help") + "\n\nEscape — " + L10n.get("filter_clear")),
            .init(id: "cloud", title: german ? "Cloud verbinden und wieder öffnen" : "Connect and reopen cloud storage", text: L10n.get("help_cloud_macos")),
            .init(id: "uebertragungen", title: L10n.get("transfer_queue"), text: L10n.get("help_transfer_queue") + "\n\n" + L10n.get("transfer_keyboard_help")),
            .init(id: "probleme", title: german ? "Dateizugriff, Vorschau und NTFS" : "File access, preview and NTFS", text: L10n.get("help_access_macos") + "\n\n" + L10n.get("help_open_macos") + "\n\n" + L10n.get("help_ntfs_safety"))]
        let panel = CommanderHelpPanel(chapters: CommanderHandbook.complete(chapters, german: german))
        helpPanel = panel; addChild(panel)
        panel.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel.view)
        NSLayoutConstraint.activate([
            panel.view.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            panel.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 100),
            panel.view.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -40),
            panel.view.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.55)])
        panel.didMove(toParent: self)
        panel.focusKeyboard()
        panel.closeRequested = { [weak self, weak panel] in
            guard let self, let panel else { return }
            let restoreFileFocus = panel.ownsKeyboardFocus
            panel.releaseKeyboardFocus()
            panel.willMove(toParent: nil); panel.view.removeFromSuperview(); panel.removeFromParent()
            if restoreFileFocus { self.activePane?.focusDisplayedFileList() }
            self.helpPanel = nil; self.applyDeferredAppearanceIfReady()
        }
        return
#else
        var sections = [L10n.get("help_message")]
        sections.append(L10n.get("help_external_drop"))
#if targetEnvironment(macCatalyst)
        sections.append(L10n.get("help_access_macos"))
        sections.append(L10n.get("help_open_macos"))
        sections.append(L10n.get("help_cloud_macos"))
        sections.append(L10n.get("help_remote_macos"))
        sections.append(L10n.get("help_desktop_parity"))
        sections.append(L10n.get("commander_help"))
        sections.append(macKeyboardShortcutsHelp())
#else
        sections.append(L10n.get("help_access_ios"))
#endif
        showScrollableDialog(
            title: L10n.get("help_title"),
            message: sections.joined(separator: "\n\n"),
            actionTitle: L10n.get("more_apps"), actionIdentifier: "HelpMoreApps",
            action: { UIApplication.shared.open(CommanderHandbook.moreAppsURL) }
        )
#endif
    }

#if targetEnvironment(macCatalyst)
    func filePaneReceivedFocus() {
        helpPanel?.releaseKeyboardFocus()
    }

    @objc func closeHelpForKeyboard() {
        guard let helpPanel, helpPanel.presentedViewController == nil else { return }
        helpPanel.closeRequested?()
    }
#endif

#if targetEnvironment(macCatalyst)
    func macKeyboardShortcutsHelp() -> String {
        [
            L10n.get("keyboard_shortcuts"),
            "⌘C — \(L10n.get("copy"))    ⌘X — \(L10n.get("cut"))    ⌘V — \(L10n.get("paste"))",
            "⌘A — \(L10n.get("select_all"))    ⌘Z — \(L10n.get("undo"))",
            "⌘O / ⌘↓ — \(L10n.get("open"))    \(L10n.get("space_key")) / ⌘Y — \(L10n.get("preview"))",
            "Return — \(L10n.get("open"))    F2 — \(L10n.get("rename_button"))    ⌘D — \(L10n.get("duplicate"))",
            "⌘, — \(L10n.get("location_settings"))    ⇧⌘T — \(L10n.get("transfer_queue"))",
            "⌘I — \(L10n.get("file_info"))    ⌘⌫ — \(L10n.get("move_to_trash"))",
            "⌘[ / ⌘] — \(L10n.get("back")) / \(L10n.get("forward"))    ⌘↑ — \(L10n.get("parent_folder"))",
            "⇧⌘G — \(L10n.get("go_to_folder"))    ⌘K — \(L10n.get("connect_to_server"))",
            "⇧⌘N — \(L10n.get("new_folder"))    ⌥⌘N — \(L10n.get("new_file"))",
            "⇧⌘C — /    ⇧⌘H — \(L10n.get("home_folder"))    ⇧⌘D — \(L10n.get("desktop_folder"))",
            "⇧⌘O — \(L10n.get("documents_folder"))    ⌥⌘L — \(L10n.get("downloads_folder"))",
            "⇧⌘. — \(L10n.get("toggle_hidden"))    Tab — \(L10n.get("switch_pane"))"
        ].joined(separator: "\n")
    }
#endif
    
    @objc func showLanguageDialog() {
        let alert = UIAlertController(title: L10n.get("language"), message: nil, preferredStyle: .actionSheet)
        for lang in Self.languageChoices {
            alert.addAction(UIAlertAction(title: lang.0, style: .default, handler: { _ in
                self.applyLanguage(lang.1)
            }))
        }
        alert.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = self.languageButton
            popover.sourceRect = self.languageButton.bounds
        }
        self.present(alert, animated: true)
    }

    static var languageChoices: [(String, String)] {
        [
            (L10n.get("language_system"), ""),
            ("Deutsch", "de"),
            ("English", "en"),
            ("Français", "fr"),
            ("Español", "es"),
            ("Italiano", "it"),
            ("Português", "pt"),
            ("Nederlands", "nl"),
            ("简体中文", "zh-Hans"),
            ("日本語", "ja"),
            ("한국어", "ko"),
            ("العربية", "ar"),
            ("हिन्दी", "hi"),
            ("Русский", "ru"),
            ("Türkçe", "tr"),
            ("Polski", "pl"),
            ("Bahasa Indonesia", "id"),
            ("Tiếng Việt", "vi"),
            ("ไทย", "th"),
            ("Українська", "uk"),
            ("Svenska", "sv")
        ]
    }

    func applyLanguage(_ code: String) {
        L10n.currentLanguage = L10n.resolvedLanguage(code.isEmpty ? Locale.current.identifier : code)
        L10n.saveLanguagePreference(code)
        rebuildApp()
    }

    func rebuildApp(status: String = L10n.get("language_changed")) {
#if targetEnvironment(macCatalyst)
        if cloudWizard != nil { deferredAppearanceStatus = status; return }
#endif
#if targetEnvironment(macCatalyst)
        // Never discard panes/cancellation controls under a running transfer or
        // an embedded settings editor. Apply appearance when both are finished.
        if operationInProgress || settingsPanel != nil || helpPanel != nil {
            deferredAppearanceStatus = status
            return
        }
#endif
#if targetEnvironment(macCatalyst)
        let reopenTransfers = transferPanel != nil
        closedTransferPanel = nil
        if let panel = transferPanel {
            panel.suspendUpdates()
            panel.willMove(toParent: nil); panel.view.removeFromSuperview(); panel.removeFromParent(); transferPanel = nil
        }
#endif
        
        for view in view.subviews {
            view.removeFromSuperview()
        }
        buildLayout()
#if targetEnvironment(macCatalyst)
        // The existing pane instances already restore their directory, filter,
        // selection and tree in createView(). Reopening both folders also made
        // the right pane active, regardless of the user's previous selection.
        for pane in [leftPane, rightPane] {
            pane?.onlineNavigation?.overrideUserInterfaceStyle = darkMode ? .dark : .light
            pane?.onlineBrowser?.refreshPresentation(darkMode: darkMode)
        }
        if reopenTransfers { showTransferQueue() }
#endif
        updateGlobalStatus(status)
    }

    func rebuildHistoryPanel() {
        // Hidden history should not rebuild all rows after every transfer update.
        // Opening it always renders the current, persisted records.
        guard historyExpanded else { return }
        historyPreviewScroll?.cancelPreviews()
        historyPanel.subviews.forEach { $0.removeFromSuperview() }
        historyPanel.constraints.filter { $0.firstAttribute == .height }.forEach { $0.isActive = false }
        let scroll = CommanderHistoryScrollView()
        historyPreviewScroll = scroll
        scroll.accessibilityIdentifier = "HistoryList"
#if targetEnvironment(macCatalyst)
        let scrollArea: UIView = CommanderVerticalScrollArea(scroll)
#else
        let scrollArea: UIView = scroll
#endif
        scrollArea.translatesAutoresizingMaskIntoConstraints = false
        historyPanel.addSubview(scrollArea)
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scrollArea.topAnchor.constraint(equalTo: historyPanel.topAnchor, constant: 4),
            scrollArea.bottomAnchor.constraint(equalTo: historyPanel.bottomAnchor, constant: -4),
            scrollArea.leadingAnchor.constraint(equalTo: historyPanel.leadingAnchor, constant: 8),
            scrollArea.trailingAnchor.constraint(equalTo: historyPanel.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])
        let filter = miniButton(label: showingPrivateTrash ? L10n.get("history_open") : L10n.get("private_trash_title"))
        filter.accessibilityIdentifier = "HistoryTrashFilter"
        filter.addAction(UIAction { [weak self] _ in
            guard let self else { return }; self.showingPrivateTrash.toggle(); self.historyPage = 0; self.rebuildHistoryPanel()
        }, for: .touchUpInside)
        stack.addArrangedSubview(filter)
        var archiveRows: [UUID: [CloudOperationRecord]] = [:]
        var archiveRepresentatives: [UUID: Int] = [:]
        if !showingPrivateTrash {
            for (index, operation) in operationHistory.enumerated() {
                if case .cloud(let record) = operation, let group = record.archiveGroup {
                    archiveRows[group, default: []].append(record)
                    archiveRepresentatives[group] = index
                }
            }
        }
        let visibleIndices = operationHistory.indices.filter { index in
            guard showingPrivateTrash else {
                if case .cloud(let record) = operationHistory[index], let group = record.archiveGroup {
                    return archiveRepresentatives[group] == index
                }
                return true
            }
            guard case .delete(let records) = operationHistory[index] else { return false }
            return !records.isEmpty && records.allSatisfy { $0.deletionToSystemTrash == false } && records.contains { !$0.completed }
        }
        if showingPrivateTrash {
            let title = UILabel(); title.text = L10n.get("private_trash_title")
            title.font = .systemFont(ofSize: 15, weight: .semibold); title.textColor = theme.primaryText
            title.accessibilityIdentifier = "PrivateTrashTitle"; stack.addArrangedSubview(title)
            let hint = UILabel(); hint.text = L10n.get("private_trash_hint"); hint.numberOfLines = 0
            hint.font = .systemFont(ofSize: 12); hint.textColor = theme.secondaryText; stack.addArrangedSubview(hint)
        }
        // Listing uses only saved metadata; no access to offline source volumes.
        let height = historyPanel.heightAnchor.constraint(equalToConstant: visibleIndices.isEmpty && !showingPrivateTrash ? 100 : 220)
#if targetEnvironment(macCatalyst)
        // History can use its scroll view when both panels share a compact window.
        height.priority = UILayoutPriority(749)
        let minimum = historyPanel.heightAnchor.constraint(greaterThanOrEqualToConstant: 100)
        minimum.priority = UILayoutPriority(760)
        minimum.isActive = true
#else
        height.priority = .defaultHigh
#endif
        height.isActive = true
        let pages = HistoryPaging.pageCount(count: visibleIndices.count)
        historyPage = max(0, min(pages - 1, historyPage))
        if visibleIndices.isEmpty {
            let label = UILabel()
            label.text = L10n.get(showingPrivateTrash ? "undo_empty" : "history_empty")
            label.textColor = theme.secondaryText
            label.font = UIFont.systemFont(ofSize: 12)
            stack.addArrangedSubview(label)
        } else {
            if pages > 1 {
                let controls = UIStackView(); controls.spacing = 8; controls.alignment = .center
                let first = miniButton(label: L10n.get("history_first"))
                first.accessibilityIdentifier = "HistoryFirst"; first.isEnabled = historyPage > 0
                first.addAction(UIAction { [weak self] _ in guard let self else { return }; self.historyPage = 0; self.rebuildHistoryPanel() }, for: .touchUpInside)
                let newer = miniButton(label: L10n.get("history_newer"))
                newer.accessibilityIdentifier = "HistoryNewer"; newer.isEnabled = historyPage > 0
                newer.addAction(UIAction { [weak self] _ in guard let self else { return }; self.historyPage -= 1; self.rebuildHistoryPanel() }, for: .touchUpInside)
                let page = UILabel(); page.text = "\(historyPage + 1) / \(pages) · \(visibleIndices.count)"
                page.accessibilityIdentifier = "HistoryPage"; page.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
                page.textColor = theme.secondaryText; page.textAlignment = .center
                let older = miniButton(label: L10n.get("history_older"))
                older.accessibilityIdentifier = "HistoryOlder"; older.isEnabled = historyPage + 1 < pages
                older.addAction(UIAction { [weak self] _ in guard let self else { return }; self.historyPage += 1; self.rebuildHistoryPanel() }, for: .touchUpInside)
                let last = miniButton(label: L10n.get("history_last"))
                last.accessibilityIdentifier = "HistoryLast"; last.isEnabled = historyPage + 1 < pages
                last.addAction(UIAction { [weak self] _ in guard let self else { return }; self.historyPage = pages - 1; self.rebuildHistoryPanel() }, for: .touchUpInside)
                controls.addArrangedSubview(first); controls.addArrangedSubview(newer); controls.addArrangedSubview(page)
                controls.addArrangedSubview(older); controls.addArrangedSubview(last)
                stack.addArrangedSubview(controls)
            }
            for visibleIndex in HistoryPaging.indices(count: visibleIndices.count, page: historyPage) {
                let index = visibleIndices[visibleIndex]
                let op = operationHistory[index]
                let cloudRows: [CloudOperationRecord]
                if case .cloud(let record) = op {
                    cloudRows = record.archiveGroup.flatMap { archiveRows[$0] } ?? [record]
                } else { cloudRows = [] }
                let title: String
                switch op {
                case .delete(let files):
                    let origin = files.allSatisfy { $0.deletionToSystemTrash == false } ? L10n.get("private_trash_title") : files.allSatisfy { $0.deletionToSystemTrash == true } ? L10n.get("system_trash_title") : L10n.get("transfer_delete_title")
                    title = origin + " · " + String(format: L10n.get("deleted_items"), files.count)
                case .move(let files): title = String(format: L10n.get("moved_items"), files.count)
                case .copy(let files):
                    if files.count == 1, files[0].createdDirectory == true {
                        title = L10n.get("folder_created", files[0].destination.lastPathComponent)
                    } else if files.count == 1, files[0].createdFile == true {
                        title = L10n.get("file_created", files[0].destination.lastPathComponent)
                    } else { title = String(format: L10n.get("copied_items"), files.count) }
                case .zip(let record): title = String(format: L10n.get("zip_created"), record.destination.lastPathComponent)
                case .rename(let record): title = String(format: L10n.get("renamed_item"), record.destination.lastPathComponent)
                case .cloud(let record): title = record.displayAction
                }
                let records: [FileUndoRecord]
                switch op {
                case .delete(let values), .move(let values), .copy(let values): records = values
                case .zip(let value), .rename(let value): records = [value]
                case .cloud: records = []
                }
                let createdAt: Date?
                let paths: String
                let canUndo: Bool
                if case .cloud(let record) = op {
                    createdAt = record.createdAt
                    paths = cloudRows.map { $0.source + " → " + $0.destination }.joined(separator: "\n")
                    canUndo = cloudRows.contains(where: \.canUndo)
                } else {
                    createdAt = records.first?.createdAt
                    paths = records.map { $0.createdDirectory == true || $0.createdFile == true ? $0.destination.path : ($0.displaySource ?? $0.source.path) + " → " + $0.destination.path }.joined(separator: "\n")
                    canUndo = records.contains { !$0.completed }
                }
                let card = UIView()
                card.backgroundColor = theme.pathBackground
                card.layer.cornerRadius = 8
                card.layer.borderWidth = 1
                card.layer.borderColor = theme.panelBorder.cgColor
                card.accessibilityIdentifier = "HistoryEntry-\(index)"
                let compact = view.bounds.width < 600
                let row = UIStackView(); row.axis = compact ? .vertical : .horizontal
                row.spacing = 12; row.alignment = compact ? .fill : .center
                row.translatesAutoresizingMaskIntoConstraints = false; card.addSubview(row)
                NSLayoutConstraint.activate([
                    row.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
                    row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
                    row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
                    row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10)])
                let content = UIStackView(); content.axis = .vertical; content.spacing = 5
                let heading = UIStackView(); heading.spacing = 5; heading.axis = compact ? .vertical : .horizontal
                let name = UILabel(); name.text = title; name.font = .systemFont(ofSize: 13, weight: .semibold)
                if let status = cloudRows.first(where: { $0.status != "undone" })?.status
                    ?? (!cloudRows.isEmpty && cloudRows.allSatisfy { $0.status == "undone" } ? "undone" : nil) {
                    name.text = title + " · " + L10n.get(status == "undone" ? "undo" : "transfer_" + status)
                }
                name.textColor = theme.primaryText; name.lineBreakMode = .byTruncatingTail
                let timestamp = UILabel()
                timestamp.text = createdAt.map { DateFormatter.localizedString(from: $0, dateStyle: .short, timeStyle: .medium) } ?? "—"
                timestamp.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
                timestamp.textColor = theme.secondaryText
                timestamp.accessibilityIdentifier = "HistoryTime-\(index)"
                timestamp.setContentCompressionResistancePriority(.required, for: .horizontal)
                timestamp.setContentHuggingPriority(.required, for: .horizontal)
                heading.addArrangedSubview(name); heading.addArrangedSubview(timestamp); content.addArrangedSubview(heading)
                let location = UILabel(); location.text = paths; location.numberOfLines = 2
                location.lineBreakMode = .byTruncatingMiddle; location.font = .systemFont(ofSize: 12)
                location.textColor = theme.secondaryText; content.addArrangedSubview(location)
                var accessibilitySummary = [name.text ?? title, timestamp.text ?? "", paths]
                if records.contains(where: \.hasUnpreservedDates) {
                    let message = L10n.get("transfer_timestamps_not_preserved")
                    let warning = UILabel(); warning.text = "⚠ " + message; warning.numberOfLines = 0
                    warning.font = .systemFont(ofSize: 12); warning.textColor = theme.secondaryText
                    content.addArrangedSubview(warning)
                    accessibilitySummary.append(message)
                }
                if let error = records.compactMap(\.historyErrorMessage).first {
                    let warning = UILabel(); warning.text = "⚠ " + error; warning.numberOfLines = 2
                    warning.font = .systemFont(ofSize: 12); warning.textColor = .systemRed
                    content.addArrangedSubview(warning)
                    accessibilitySummary.append(error)
                }
                let cloudFailures = cloudRows.compactMap(\.failureMessage)
                if let error = cloudFailures.first {
                    let warning = UILabel(); warning.text = "⚠ " + error; warning.numberOfLines = 2
                    warning.font = .systemFont(ofSize: 12); warning.textColor = .systemRed; content.addArrangedSubview(warning)
                    accessibilitySummary.append(error)
                }
                let earlierFailure: String?
                if !cloudRows.isEmpty { earlierFailure = cloudRows.compactMap { $0.earlierTransferFailure?.message }.first }
                else { earlierFailure = records.compactMap { $0.earlierTransferFailure?.message }.first }
                if let earlierFailure {
                    let message = L10n.get("transfer_previous_error") + " " + earlierFailure
                    let notice = UILabel(); notice.text = message; notice.numberOfLines = 0
                    notice.font = .systemFont(ofSize: 12); notice.textColor = theme.secondaryText
                    content.addArrangedSubview(notice)
                    accessibilitySummary.append(message)
                }
                if !canUndo {
                    let hint = UILabel(); hint.text = L10n.get("history_undo_unavailable")
                    hint.font = .systemFont(ofSize: 11); hint.textColor = theme.secondaryText
                    content.addArrangedSubview(hint)
                    accessibilitySummary.append(L10n.get("history_undo_unavailable"))
                }
                // Read the descriptive text together, with separate stops for
                // the thumbnail and each action.
                timestamp.accessibilityLabel = accessibilitySummary.filter { !$0.isEmpty }.joined(separator: "\n")
                var accessibleElements: [UIView] = [timestamp]
                if !showingPrivateTrash, let candidates = records.lazy.map({ HistoryThumbnailInput.candidates(source: $0.source, destination: $0.destination) }).first(where: { !$0.isEmpty }) {
                    let preview = CommanderHistoryThumbnail(candidates: candidates, index: index)
                    row.addArrangedSubview(preview); scroll.previews.append(preview)
                    accessibleElements.append(preview)
                }
                row.addArrangedSubview(content)
                let actions = UIStackView(); actions.spacing = 12; actions.alignment = .center
                if compact { actions.addArrangedSubview(UIView()) }
                let details = UIButton(type: .system)
                details.setImage(UIImage(systemName: "info.circle"), for: .normal)
                details.accessibilityLabel = L10n.get("history_details")
                details.accessibilityIdentifier = "HistoryDetails-\(index)"
                details.widthAnchor.constraint(equalToConstant: 36).isActive = true
                details.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
                let backupPaths = records.compactMap { $0.replacedBackup?.path }
                var detailText = [timestamp.text ?? "", paths] + backupPaths + records.compactMap(\.historyErrorMessage)
                if records.contains(where: \.hasUnpreservedDates) { detailText.append(L10n.get("transfer_timestamps_not_preserved")) }
                detailText += cloudFailures
                for record in cloudRows {
                    if let paths = record.retainedUploadPaths ?? record.undo?.retainedUploadPaths, !paths.isEmpty {
                        detailText.append(String(format: L10n.get("recovery_retained"), paths.joined(separator: "\n")))
                    }
                }
                details.addAction(UIAction { [weak self] _ in
                    guard let self, !self.operationInProgress, self.presentedViewController == nil else { return }
                    self.showScrollableDialog(title: title, message: detailText.joined(separator: "\n\n"))
                }, for: .touchUpInside)
                actions.addArrangedSubview(details)
                let undo = miniButton(label: "↶ " + L10n.get("undo"))
                undo.accessibilityIdentifier = "HistoryUndo-\(index)"
                undo.isEnabled = canUndo && !operationInProgress
                undo.alpha = canUndo ? 1 : 0.45
                undo.widthAnchor.constraint(equalToConstant: 140).isActive = true
                undo.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
                undo.setContentCompressionResistancePriority(.required, for: .horizontal)
                undo.addAction(UIAction { [weak self] _ in self?.undoOperation(at: index) }, for: .touchUpInside)
                actions.addArrangedSubview(undo)
                row.addArrangedSubview(actions)
                card.accessibilityElements = accessibleElements + [details, undo]
                stack.addArrangedSubview(card)
            }
        }
    }

}
