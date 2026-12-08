import Foundation
#if targetEnvironment(macCatalyst)
import UIKit
#endif

/// Pure value model for per-pane folder tabs. Shared between UI and unit tests.
struct CommanderPaneTab: Equatable, Codable {
    let id: UUID
    var path: String
    var title: String

    init(id: UUID = UUID(), path: String, title: String) {
        self.id = id
        self.path = path
        self.title = title.isEmpty ? path : title
    }
}

/// Bounded per-pane tab state machine. Guarantees at least one tab remains open.
struct CommanderPaneTabState: Equatable {
    static let maxTabs = 12

    private(set) var tabs: [CommanderPaneTab]
    private(set) var activeIndex: Int

    var activeTab: CommanderPaneTab { tabs[activeIndex] }
    var canCloseActiveTab: Bool { tabs.count > 1 }
    var canOpenNewTab: Bool { tabs.count < Self.maxTabs }

    init(initialPath: String = "/", initialTitle: String = "/") {
        self.tabs = [CommanderPaneTab(path: initialPath, title: initialTitle)]
        self.activeIndex = 0
    }

    init(tabs: [CommanderPaneTab], activeIndex: Int) {
        let bounded = Array(tabs.prefix(Self.maxTabs))
        if bounded.isEmpty {
            self.tabs = [CommanderPaneTab(path: "/", title: "/")]
            self.activeIndex = 0
        } else {
            self.tabs = bounded
            self.activeIndex = max(0, min(activeIndex, bounded.count - 1))
        }
    }

    mutating func updateActiveTab(path: String, title: String) {
        let normalizedTitle = title.isEmpty ? path : title
        tabs[activeIndex].path = path
        tabs[activeIndex].title = normalizedTitle
    }

    @discardableResult
    mutating func openNewTab(path: String? = nil, title: String? = nil) -> CommanderPaneTab? {
        guard canOpenNewTab else { return nil }
        let targetPath = path ?? activeTab.path
        let targetTitle = title ?? activeTab.title
        let created = CommanderPaneTab(path: targetPath, title: targetTitle)
        let insertion = activeIndex + 1
        tabs.insert(created, at: insertion)
        activeIndex = insertion
        return created
    }

    @discardableResult
    mutating func selectTab(at index: Int) -> CommanderPaneTab? {
        guard tabs.indices.contains(index) else { return nil }
        activeIndex = index
        return tabs[activeIndex]
    }

    @discardableResult
    mutating func closeTab(at index: Int) -> CommanderPaneTab? {
        guard tabs.count > 1, tabs.indices.contains(index) else { return nil }
        tabs.remove(at: index)
        if activeIndex >= tabs.count {
            activeIndex = tabs.count - 1
        } else if index < activeIndex {
            activeIndex -= 1
        }
        return tabs[activeIndex]
    }

    @discardableResult
    mutating func closeActiveTab() -> CommanderPaneTab? {
        closeTab(at: activeIndex)
    }

    @discardableResult
    mutating func selectNextTab() -> CommanderPaneTab? {
        guard tabs.count > 1 else { return nil }
        activeIndex = (activeIndex + 1) % tabs.count
        return tabs[activeIndex]
    }

    @discardableResult
    mutating func selectPreviousTab() -> CommanderPaneTab? {
        guard tabs.count > 1 else { return nil }
        activeIndex = (activeIndex - 1 + tabs.count) % tabs.count
        return tabs[activeIndex]
    }

    private struct Persisted: Codable {
        let tabs: [CommanderPaneTab]
        let activeIndex: Int
    }

    static func storageKey(forPane paneID: String) -> String {
        "pane_tabs_v1_\(paneID)"
    }

    func save(to defaults: UserDefaults = .commander, forPane paneID: String) {
        let payload = Persisted(tabs: tabs, activeIndex: activeIndex)
        if let data = try? JSONEncoder().encode(payload) {
            defaults.set(data, forKey: Self.storageKey(forPane: paneID))
        }
    }

    static func load(
        from defaults: UserDefaults = .commander,
        forPane paneID: String,
        fallbackPath: String,
        fallbackTitle: String,
        isValidDirectory: (String) -> Bool = { path in
            var isDir: ObjCBool = false
            return path.hasPrefix("/") && FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
        }
    ) -> CommanderPaneTabState {
        guard let data = defaults.data(forKey: storageKey(forPane: paneID)),
              let decoded = try? JSONDecoder().decode(Persisted.self, from: data) else {
            return CommanderPaneTabState(initialPath: fallbackPath, initialTitle: fallbackTitle)
        }
        var validTabs: [CommanderPaneTab] = []
        var mappedActiveIndex = 0
        for (idx, tab) in decoded.tabs.prefix(maxTabs).enumerated() where isValidDirectory(tab.path) {
            if idx == decoded.activeIndex { mappedActiveIndex = validTabs.count }
            validTabs.append(tab)
        }
        guard !validTabs.isEmpty else {
            return CommanderPaneTabState(initialPath: fallbackPath, initialTitle: fallbackTitle)
        }
        return CommanderPaneTabState(tabs: validTabs, activeIndex: mappedActiveIndex)
    }
}

#if targetEnvironment(macCatalyst)
/// Compact horizontal folder-tab strip for a desktop CommanderPane.
@MainActor final class CommanderPaneTabBar: UIView {
    var onSelectTab: ((Int) -> Void)?
    var onCloseTab: ((Int) -> Void)?
    var onNewTab: (() -> Void)?

    private let paneID: String
    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let addButton = UIButton(type: .system)

    init(paneID: String) {
        self.paneID = paneID
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 28).isActive = true

        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        stack.axis = .horizontal
        stack.spacing = 4
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)

        addButton.setTitle("+", for: .normal)
        addButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        addButton.layer.cornerRadius = 5
        addButton.layer.borderWidth = 1
        addButton.accessibilityIdentifier = "Pane-\(paneID)-NewTab"
        addButton.accessibilityLabel = L10n.get("tab_new")
        addButton.translatesAutoresizingMaskIntoConstraints = false
        addButton.addTarget(self, action: #selector(handleNewTab), for: .touchUpInside)

        addSubview(scrollView)
        addSubview(addButton)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            scrollView.trailingAnchor.constraint(equalTo: addButton.leadingAnchor, constant: -4),

            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            stack.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),

            addButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            addButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            addButton.widthAnchor.constraint(equalToConstant: 24),
            addButton.heightAnchor.constraint(equalToConstant: 22),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func render(state: CommanderPaneTabState, theme: ViewController.ThemeColors) {
        backgroundColor = theme.headerBackground
        addButton.backgroundColor = theme.buttonBackground
        addButton.layer.borderColor = theme.buttonBorder.cgColor
        addButton.setTitleColor(theme.buttonText, for: .normal)
        addButton.isEnabled = state.canOpenNewTab
        addButton.alpha = state.canOpenNewTab ? 1.0 : 0.45

        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, tab) in state.tabs.enumerated() {
            let active = index == state.activeIndex
            let pill = UIView()
            pill.layer.cornerRadius = 5
            pill.layer.borderWidth = 1
            pill.backgroundColor = active ? theme.selectionBackground : theme.buttonBackground
            pill.layer.borderColor = (active ? theme.panelBorder : theme.buttonBorder).cgColor
            pill.translatesAutoresizingMaskIntoConstraints = false
            pill.heightAnchor.constraint(equalToConstant: 22).isActive = true

            let row = UIStackView()
            row.axis = .horizontal
            row.spacing = 2
            row.alignment = .center
            row.translatesAutoresizingMaskIntoConstraints = false
            pill.addSubview(row)

            let titleButton = UIButton(type: .system)
            titleButton.setTitle(tab.title, for: .normal)
            titleButton.titleLabel?.font = .systemFont(ofSize: 11, weight: active ? .semibold : .regular)
            titleButton.titleLabel?.lineBreakMode = .byTruncatingMiddle
            titleButton.setTitleColor(active ? theme.primaryText : theme.buttonText, for: .normal)
            titleButton.tag = index
            titleButton.accessibilityIdentifier = "Pane-\(paneID)-Tab-\(index)"
            titleButton.addTarget(self, action: #selector(handleSelectTab(_:)), for: .touchUpInside)
            titleButton.widthAnchor.constraint(lessThanOrEqualToConstant: 150).isActive = true
            row.addArrangedSubview(titleButton)

            if state.tabs.count > 1 {
                let closeButton = UIButton(type: .system)
                closeButton.setTitle("×", for: .normal)
                closeButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
                closeButton.setTitleColor(active ? theme.primaryText : theme.secondaryText, for: .normal)
                closeButton.tag = index
                closeButton.accessibilityIdentifier = "Pane-\(paneID)-CloseTab-\(index)"
                closeButton.widthAnchor.constraint(equalToConstant: 16).isActive = true
                closeButton.addTarget(self, action: #selector(handleCloseTab(_:)), for: .touchUpInside)
                row.addArrangedSubview(closeButton)
            }

            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: pill.topAnchor),
                row.bottomAnchor.constraint(equalTo: pill.bottomAnchor),
                row.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 6),
                row.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: state.tabs.count > 1 ? -4 : -6),
            ])
            stack.addArrangedSubview(pill)
        }
    }

    @objc private func handleSelectTab(_ sender: UIButton) { onSelectTab?(sender.tag) }
    @objc private func handleCloseTab(_ sender: UIButton) { onCloseTab?(sender.tag) }
    @objc private func handleNewTab() { onNewTab?() }
}
#endif
