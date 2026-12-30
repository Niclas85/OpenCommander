#if targetEnvironment(macCatalyst)
import UIKit

final class TransferQueuePanel: UIViewController {
    private enum StatusFilter: Int, CaseIterable {
        case all, active, paused, failed, completed

        @MainActor
        func matches(_ card: CommanderTransferCard) -> Bool {
            switch self {
            case .all: return true
            case .active: return card.state == .running || card.state == .queued
            case .paused: return card.state == .paused
            case .failed: return card.state == .failed
            case .completed: return card.state == .completed || card.state == .cancelled
            }
        }

        var localizationKey: String {
            switch self {
            case .all: return "transfer_filter_all"
            case .active: return "transfer_filter_active"
            case .paused: return "transfer_filter_paused"
            case .failed: return "transfer_filter_failed"
            case .completed: return "transfer_filter_completed"
            }
        }
    }

    let queue: DurableTransferQueue
    private let cloudQueue: CloudTransferQueue?
    private let cloudStoreUnavailable: Bool
    private var localJobs: [DurableTransferQueue.Job] = []
    private var cloudJobs: [CloudTransferQueue.Job] = []
    private var cloudCapturedAt = ProcessInfo.processInfo.systemUptime
    private var localStoreError: String?
    var operationError: ((String) -> Void)?
    var openDestinationRequested: ((URL) -> Void)?
    var canRetryHistorySave: (() -> Bool)?
    var retryHistorySave: (() -> Void)?
    private let stack = UIStackView()
    private let scroll = UIScrollView()
    private let selector = UISegmentedControl(items: ["1", "2", "3", "4"])
    private let concurrency = UILabel()
    private var appliedLimit = 2
    private let filterControl = UISegmentedControl(items: StatusFilter.allCases.map { L10n.get($0.localizationKey) })
    private var activeFilter: StatusFilter = .all
    private let pauseAll = UIButton(type: .system)
    private let resumeAll = UIButton(type: .system)
    private let retrySave = UIButton(type: .system)
    private let removeCompleted = UIButton(type: .system)
    private let pageControls = UIStackView()
    private let newerPage = UIButton(type: .system)
    private let olderPage = UIButton(type: .system)
    private let pageLabel = UILabel()
    private var pageIndex = 0
    private var pageHeight: NSLayoutConstraint!
    private var rendered: [CommanderTransferCard] = []
    private var filteredRendered: [CommanderTransferCard] = []
    private struct Controls {
        let icon: UIImageView
        let name: UILabel; let compact: UIButton; let pause: UIButton; let resume: UIButton
        let cancel: UIButton; let forget: UIButton; let openFolder: UIButton
        let progress: UIProgressView; let activity: UIActivityIndicatorView
        let route: UILabel; let details: UILabel; let summary: UILabel; let error: UILabel; let timestamp: String; let report: UIButton
    }
    private var controls: [String: Controls] = [:]
    private var renderedStoreError: String?
    private var keyboardJob: String?
    private var durationTimer: Timer?
    private var rateEstimators: [String: TransferRateEstimator] = [:]
    private var rateEstimates: [String: TransferRateEstimator.Estimate] = [:]
    var closeRequested: (() -> Void)?
    var heightRequested: ((CGFloat, Bool) -> Void)?
    private var resizeStart: CGFloat = 0
    init(queue: DurableTransferQueue, cloudQueue: CloudTransferQueue? = nil, cloudStoreUnavailable: Bool = false) {
        self.queue = queue
        self.cloudQueue = cloudQueue
        self.cloudStoreUnavailable = cloudStoreUnavailable
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { durationTimer?.invalidate() }
    func suspendUpdates() {
        durationTimer?.invalidate()
        durationTimer = nil
    }
    func uses(_ queue: DurableTransferQueue, cloudQueue: CloudTransferQueue?, cloudStoreUnavailable: Bool) -> Bool {
        self.queue === queue && self.cloudQueue === cloudQueue && self.cloudStoreUnavailable == cloudStoreUnavailable
    }

    override var canBecomeFirstResponder: Bool { true }
    override var keyCommands: [UIKeyCommand]? {
        func key(_ input: String, _ modifiers: UIKeyModifierFlags = [], _ action: Selector) -> UIKeyCommand {
            let command = UIKeyCommand(input: input, modifierFlags: modifiers, action: action)
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
        return [key(UIKeyCommand.inputEscape, [], #selector(closeFromKeyboard)),
                key("\t", [], #selector(nextJob)), key("\t", .shift, #selector(previousJob)),
                key(UIKeyCommand.inputDownArrow, [], #selector(nextJob)), key(UIKeyCommand.inputUpArrow, [], #selector(previousJob)),
                key(" ", [], #selector(detailsFromKeyboard)), key("\r", [], #selector(detailsFromKeyboard)),
                key("p", [], #selector(pauseFromKeyboard)), key("r", [], #selector(resumeFromKeyboard)),
                key("c", [], #selector(cancelFromKeyboard)), key(UIKeyCommand.inputDelete, [], #selector(forgetFromKeyboard)),
                key("p", .shift, #selector(pauseAllFromKeyboard)), key("r", .shift, #selector(resumeAllFromKeyboard)),
                key(UIKeyCommand.inputDelete, [.command, .shift], #selector(removeCompletedFromKeyboard))]
    }
    func focusKeyboard() {
        loadViewIfNeeded()
        becomeFirstResponder()
        if keyboardJob == nil { selectKeyboardJob(CommanderTransferCard.page(filteredRendered, index: pageIndex).jobs.first?.id) }
    }
    func focusLocalJob(_ id: UUID) { focusJob(.local(id)) }
    func focusJob(_ identity: CommanderTransferCard.Identity) {
        loadViewIfNeeded()
        if activeFilter != .all {
            activeFilter = .all
            filterControl.selectedSegmentIndex = 0
            renderCards(rendered, limit: appliedLimit, error: renderedStoreError, force: true)
        }
        selectKeyboardJob(identity.value)
    }
    private func selectKeyboardJob(_ id: String?) {
        keyboardJob = id
        if let id {
            let pages = CommanderTransferCard.page(filteredRendered, index: 0).count
            if let index = (0..<pages).first(where: { CommanderTransferCard.page(filteredRendered, index: $0).jobs.contains { $0.id == id } }), index != pageIndex {
                pageIndex = index
                renderCards(rendered, limit: appliedLimit, error: renderedStoreError, force: true)
            }
        }
        decorateKeyboardJob()
        if let id, let card = stack.arrangedSubviews.first(where: { $0.accessibilityIdentifier == "TransferCard-\(id)" }) {
            view.layoutIfNeeded()
            scroll.scrollRectToVisible(card.convert(card.bounds, to: stack), animated: false)
        }
        becomeFirstResponder()
    }
    private func decorateKeyboardJob() {
        for card in stack.arrangedSubviews {
            card.layer.borderWidth = keyboardJob.map { card.accessibilityIdentifier == "TransferCard-\($0)" } == true ? 2 : 0
            card.layer.borderColor = UIColor.systemBlue.cgColor
        }
        view.accessibilityValue = keyboardJob.flatMap { id in rendered.first { $0.id == id }?.destination }
    }
    private func advanceJob(_ delta: Int) {
        let jobs = Array(filteredRendered.reversed())
        guard !jobs.isEmpty else { return }
        let index = keyboardJob.flatMap { id in jobs.firstIndex { $0.id == id } }
            .map { ($0 + delta + jobs.count) % jobs.count } ?? (delta > 0 ? 0 : jobs.count - 1)
        selectKeyboardJob(jobs[index].id)
    }
    private func keyboardAction(_ control: (Controls) -> UIButton) {
        guard let id = keyboardJob, let refs = controls[id] else { return }
        let button = control(refs)
        guard button.isEnabled, !button.isHidden else { return }
        button.sendActions(for: .touchUpInside)
    }
    @objc private func nextJob() { advanceJob(1) }
    @objc private func previousJob() { advanceJob(-1) }
    @objc private func closeFromKeyboard() { closeRequested?() }
    @objc private func detailsFromKeyboard() { keyboardAction { $0.compact } }
    @objc private func pauseFromKeyboard() { keyboardAction { $0.pause } }
    @objc private func resumeFromKeyboard() { keyboardAction { $0.resume } }
    @objc private func cancelFromKeyboard() { keyboardAction { $0.cancel } }
    @objc private func forgetFromKeyboard() { keyboardAction { $0.forget } }
    @objc private func pauseAllFromKeyboard() { if pauseAll.isEnabled { controlAll(pause: true) } }
    @objc private func resumeAllFromKeyboard() { if resumeAll.isEnabled { controlAll(pause: false) } }
    @objc private func removeCompletedFromKeyboard() { if removeCompleted.isEnabled { removeCompletedCards() } }
    func handleForwardDelete(removeCompleted: Bool) -> Bool {
        guard isFirstResponder, presentedViewController == nil else { return false }
        if removeCompleted { removeCompletedFromKeyboard() }
        else { forgetFromKeyboard() }
        return true
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground
        view.layer.cornerRadius = 12; view.clipsToBounds = true
        view.accessibilityIdentifier = "TransferQueuePanel"

        let grip = UIView(); grip.translatesAutoresizingMaskIntoConstraints = false
        grip.accessibilityIdentifier = "TransferPanelDivider"
        grip.accessibilityLabel = L10n.get("transfer_resize")
        grip.backgroundColor = .clear
        grip.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(resizePanel(_:))))
        let gripLine = UIView(); gripLine.translatesAutoresizingMaskIntoConstraints = false
        gripLine.backgroundColor = .separator
        let gripPill = UIView(); gripPill.translatesAutoresizingMaskIntoConstraints = false
        gripPill.backgroundColor = .tertiaryLabel
        gripPill.layer.cornerRadius = 2
        grip.addSubview(gripLine); grip.addSubview(gripPill)
        NSLayoutConstraint.activate([
            gripLine.topAnchor.constraint(equalTo: grip.topAnchor),
            gripLine.leadingAnchor.constraint(equalTo: grip.leadingAnchor),
            gripLine.trailingAnchor.constraint(equalTo: grip.trailingAnchor),
            gripLine.heightAnchor.constraint(equalToConstant: 1),
            gripPill.centerXAnchor.constraint(equalTo: grip.centerXAnchor),
            gripPill.centerYAnchor.constraint(equalTo: grip.centerYAnchor),
            gripPill.widthAnchor.constraint(equalToConstant: 36),
            gripPill.heightAnchor.constraint(equalToConstant: 4),
        ])
        view.addSubview(grip)

        let title = UILabel(); title.text = L10n.get("transfer_queue")
        title.accessibilityHint = L10n.get("transfer_keyboard_help")
        title.font = .boldSystemFont(ofSize: 15)
        concurrency.font = .systemFont(ofSize: 12)
        concurrency.textColor = .secondaryLabel
        selector.accessibilityIdentifier = "TransferParallelism"
        selector.accessibilityLabel = L10n.get("transfer_parallel")
        selector.addAction(UIAction { [weak self] _ in
            guard let self else { return }; self.changeLimit(self.selector.selectedSegmentIndex + 1)
        }, for: .valueChanged)
        let done = UIButton(type: .system); done.setTitle(L10n.get("settings_done"), for: .normal)
        done.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        done.addAction(UIAction { [weak self] _ in self?.closeRequested?() }, for: .touchUpInside)
        retrySave.setTitle(L10n.get("directory_retry"), for: .normal)
        retrySave.accessibilityIdentifier = "TransferRetrySave"
        retrySave.isHidden = true
        retrySave.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.queue.retryPersistence()
            self.cloudQueue?.retryPersistence()
            self.retryHistorySave?()
        }, for: .touchUpInside)

        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let checks = UIButton(type: .system)
        checks.accessibilityIdentifier = "TransferNTFSChecks"
        let label = L10n.get("transfer_ntfs_checks")
        checks.accessibilityLabel = label
        checks.toolTip = label
        checks.setImage(UIImage(systemName: "checkmark.shield"), for: .normal)
        checks.setImage(UIImage(systemName: "checkmark.shield.fill"), for: .selected)
        let key = DurableTransferQueue.extraNTFSChecksKey
        checks.isSelected = UserDefaults.standard.bool(forKey: key)
        checks.showsMenuAsPrimaryAction = true
        checks.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak checks] complete in
            let enabled = UserDefaults.standard.bool(forKey: key)
            complete([UIAction(title: label, state: enabled ? .on : .off) { _ in
                UserDefaults.standard.set(!enabled, forKey: key)
                checks?.isSelected = !enabled
            }])
        }])
        let topRow = UIStackView(arrangedSubviews: [title, concurrency, selector, checks, spacer, retrySave, done])
        topRow.spacing = 10; topRow.alignment = .center

        filterControl.selectedSegmentIndex = 0
        filterControl.accessibilityIdentifier = "TransferFilterControl"
        filterControl.addAction(UIAction { [weak self] _ in
            guard let self, let chosen = StatusFilter(rawValue: self.filterControl.selectedSegmentIndex) else { return }
            self.activeFilter = chosen
            self.pageIndex = 0
            self.renderCards(self.rendered, limit: self.appliedLimit, error: self.renderedStoreError, force: true)
        }, for: .valueChanged)

        pauseAll.setTitle(L10n.get("transfer_pause_all"), for: .normal)
        resumeAll.setTitle(L10n.get("transfer_resume_all"), for: .normal)
        pauseAll.titleLabel?.font = .systemFont(ofSize: 12)
        resumeAll.titleLabel?.font = .systemFont(ofSize: 12)
        pauseAll.accessibilityIdentifier = "TransferPauseAll"
        resumeAll.accessibilityIdentifier = "TransferResumeAll"
        removeCompleted.setTitle(L10n.get("transfer_remove_completed"), for: .normal)
        removeCompleted.titleLabel?.font = .systemFont(ofSize: 12)
        removeCompleted.titleLabel?.numberOfLines = 1
        removeCompleted.accessibilityIdentifier = "TransferRemoveCompleted"
        removeCompleted.addAction(UIAction { [weak self] _ in self?.removeCompletedCards() }, for: .touchUpInside)
        pauseAll.addAction(UIAction { [weak self] _ in self?.controlAll(pause: true) }, for: .touchUpInside)
        resumeAll.addAction(UIAction { [weak self] _ in self?.controlAll(pause: false) }, for: .touchUpInside)
        [pauseAll, resumeAll, removeCompleted].forEach { $0.setContentCompressionResistancePriority(.required, for: .horizontal) }

        let controlsSpacer = UIView()
        controlsSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let secondRow = UIStackView(arrangedSubviews: [filterControl, controlsSpacer, pauseAll, resumeAll, removeCompleted])
        secondRow.spacing = 10; secondRow.alignment = .center

        let header = UIStackView(arrangedSubviews: [topRow, secondRow])
        header.axis = .vertical; header.spacing = 6
        header.translatesAutoresizingMaskIntoConstraints = false

        newerPage.setTitle(L10n.get("transfer_newer"), for: .normal)
        olderPage.setTitle(L10n.get("transfer_older"), for: .normal)
        newerPage.accessibilityIdentifier = "TransferPageNewer"
        olderPage.accessibilityIdentifier = "TransferPageOlder"
        pageLabel.accessibilityIdentifier = "TransferPageStatus"
        pageLabel.font = .systemFont(ofSize: 12)
        newerPage.addAction(UIAction { [weak self] _ in self?.changePage(-1) }, for: .touchUpInside)
        olderPage.addAction(UIAction { [weak self] _ in self?.changePage(1) }, for: .touchUpInside)
        [newerPage, pageLabel, olderPage].forEach { pageControls.addArrangedSubview($0) }
        pageControls.spacing = 12; pageControls.alignment = .center
        pageControls.translatesAutoresizingMaskIntoConstraints = false
        pageHeight = pageControls.heightAnchor.constraint(equalToConstant: 0)

        scroll.accessibilityIdentifier = "TransferList"
        let scrollArea = CommanderVerticalScrollArea(scroll)
        scrollArea.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical; stack.spacing = 8; stack.translatesAutoresizingMaskIntoConstraints = false

        let hintLabel = UILabel()
        hintLabel.text = L10n.get("transfer_keyboard_help")
        hintLabel.font = .systemFont(ofSize: 10)
        hintLabel.textColor = .tertiaryLabel
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(header); view.addSubview(pageControls); view.addSubview(scrollArea); scroll.addSubview(stack); view.addSubview(hintLabel)
        NSLayoutConstraint.activate([
            grip.topAnchor.constraint(equalTo: view.topAnchor),
            grip.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            grip.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            grip.heightAnchor.constraint(equalToConstant: 12),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            header.topAnchor.constraint(equalTo: grip.bottomAnchor, constant: 2),
            pageControls.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 2),
            pageControls.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            pageControls.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -12),
            pageHeight,
            scrollArea.topAnchor.constraint(equalTo: pageControls.bottomAnchor, constant: 6),
            scrollArea.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            scrollArea.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            scrollArea.bottomAnchor.constraint(equalTo: hintLabel.topAnchor, constant: -4),
            hintLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            hintLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            hintLabel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)])
    }
    @objc private func resizePanel(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began { resizeStart = view.bounds.height }
        if [.began, .changed, .ended, .cancelled].contains(gesture.state) {
            heightRequested?(resizeStart - gesture.translation(in: view.superview).y, gesture.state == .ended)
        }
    }
    private func changePage(_ delta: Int) {
        pageIndex += delta
        renderCards(rendered, limit: appliedLimit, error: renderedStoreError, force: true)
    }
    func render(_ jobs: [DurableTransferQueue.Job], limit: Int, error: String?,
                initialCloudJobs: [CloudTransferQueue.Job]? = nil, force: Bool = false) {
        localJobs = jobs; localStoreError = error
        if let initialCloudJobs, cloudQueue != nil {
            cloudJobs = initialCloudJobs
            cloudCapturedAt = ProcessInfo.processInfo.systemUptime
        }
        renderCombined(limit: limit, force: force)
    }
    func renderCloud(_ jobs: [CloudTransferQueue.Job], force: Bool = false) {
        guard cloudQueue != nil else { return }
        cloudJobs = jobs; cloudCapturedAt = ProcessInfo.processInfo.systemUptime
        renderCombined(limit: appliedLimit, force: force)
    }
    private func refreshSaveRetry() {
        let history = canRetryHistorySave?() == true
        let local = localStoreError == "transfer_store_space"
        retrySave.isHidden = !history && !local && cloudQueue?.storeSpaceRetryable != true
        retrySave.isEnabled = history || local || cloudQueue?.canRetryPersistence == true
    }
    private func renderCombined(limit: Int, force: Bool = false) {
        var errors = localStoreError.map { [L10n.get($0)] } ?? []
        if cloudStoreUnavailable || cloudQueue?.storeFailed == true {
            let key = cloudQueue?.storeSpaceRetryable == true ? "transfer_store_space" : "transfer_store_error"
            errors.append(L10n.get("cloud_storage") + " · " + L10n.get(key))
        }
        renderCards(CommanderTransferCard.merge(local: localJobs, cloud: cloudJobs, uptime: cloudCapturedAt), limit: limit,
            error: errors.isEmpty ? nil : errors.joined(separator: "\n"), force: force)
    }
    private func cloudAction(_ action: (CloudTransferQueue) throws -> Void) {
        guard let cloudQueue else { return }
        do { try action(cloudQueue) }
        catch {
            if cloudQueue.storeFailed {
                operationError?(cloudQueue.storeSpaceRetryable ? "transfer_store_space" : "transfer_store_error")
            }
        }
        cloudJobs = cloudQueue.snapshot(); cloudCapturedAt = ProcessInfo.processInfo.systemUptime
        renderCombined(limit: appliedLimit)
    }
    private func control(_ card: CommanderTransferCard, _ command: DurableFileCopy.Control) {
        switch card.identity {
        case .local(let id): queue.control(id, command)
        case .cloud(let id): cloudAction { cloud in
            switch command { case .proceed: try cloud.resume(id); case .pause: try cloud.control(id, .pause); case .cancel: try cloud.control(id, .cancel) }
        }
        }
    }
    private func compact(_ card: CommanderTransferCard) {
        switch card.identity { case .local(let id): queue.compact(id); case .cloud(let id): cloudAction { try $0.toggleCompact(id) } }
    }
    private func forget(_ card: CommanderTransferCard) {
        switch card.identity { case .local(let id): queue.forget(id); case .cloud(let id): cloudAction { try $0.forget(id) } }
    }
    private func controlAll(pause: Bool) {
        queue.controlAll(pause ? .pause : .proceed)
        cloudAction { if pause { try $0.pauseAll() } else { try $0.resumeAll() } }
    }
    private func removeCompletedCards() {
        queue.forgetCompleted(); cloudAction { try $0.forgetCompleted() }
    }
    private func changeLimit(_ value: Int) {
        queue.setLimit(value)
    }
    private func updateFilterCounts(_ jobs: [CommanderTransferCard]) {
        for filter in StatusFilter.allCases {
            let count = jobs.filter { filter.matches($0) }.count
            let base = L10n.get(filter.localizationKey)
            let label = count > 0 ? "\(base) (\(count))" : base
            if filterControl.titleForSegment(at: filter.rawValue) != label {
                filterControl.setTitle(label, forSegmentAt: filter.rawValue)
            }
        }
    }
    private func statusVisual(for state: DurableTransferQueue.State) -> (String, UIColor) {
        switch state {
        case .running: return ("arrow.triangle.2.circlepath", .systemBlue)
        case .queued: return ("clock", .secondaryLabel)
        case .paused: return ("pause.circle.fill", .systemOrange)
        case .failed: return ("exclamationmark.triangle.fill", .systemRed)
        case .completed: return ("checkmark.circle.fill", .systemGreen)
        case .cancelled: return ("xmark.circle", .secondaryLabel)
        }
    }
    private func renderCards(_ jobs: [CommanderTransferCard], limit: Int, error: String?, force: Bool = false) {
        pauseAll.isEnabled = jobs.contains { [.queued, .running].contains($0.state) && $0.requestedControl != "pause" }
        resumeAll.isEnabled = jobs.contains { [.paused, .failed].contains($0.state) && $0.requestedControl != "cancel" }
        removeCompleted.isEnabled = jobs.contains { $0.state == .completed && $0.canForget }
        loadViewIfNeeded()
        appliedLimit = limit
        selector.selectedSegmentIndex = limit - 1
        let running = jobs.filter { $0.state == .running }.count
        concurrency.text = L10n.get("transfer_parallel") + " \(running)/\(limit)"
        updateFilterCounts(jobs)
        let visibleJobs = jobs.filter { activeFilter.matches($0) }
        refreshSaveRetry()
        let ids = Set(jobs.map(\.id))
        rateEstimators = rateEstimators.filter { ids.contains($0.key) }
        rateEstimates = rateEstimates.filter { ids.contains($0.key) }
        if let id = keyboardJob, !visibleJobs.contains(where: { $0.id == id }) { keyboardJob = nil }
        let removedCompletion = rendered.contains { $0.state == .completed && !ids.contains($0.id) }
        if removedCompletion {
            pageIndex = 0
            keyboardJob = nil
        }
        let page = CommanderTransferCard.page(visibleJobs, index: pageIndex)
        pageIndex = page.index
        let showsPages = page.count > 1
        newerPage.isEnabled = page.index > 0
        olderPage.isEnabled = page.index + 1 < page.count
        pageLabel.text = showsPages
            ? String(format: L10n.get("transfer_page_status"), page.index + 1, page.count, visibleJobs.count) : nil
        pageControls.isHidden = !showsPages
        pageControls.accessibilityElementsHidden = !showsPages
        pageHeight.constant = showsPages ? 28 : 0
        if jobs.contains(where: { $0.state == .running }) {
            if durationTimer == nil {
                durationTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        for job in CommanderTransferCard.page(self.filteredRendered, index: self.pageIndex).jobs where job.state == .running {
                            guard let refs = self.controls[job.id] else { continue }
                            self.updateDetails(job, controls: refs)
                        }
                    }
                }
            }
        } else { durationTimer?.invalidate(); durationTimer = nil }
        if !force, filteredRendered.map(\.id) == visibleJobs.map(\.id), rendered.map(\.id) == jobs.map(\.id), renderedStoreError == error, !controls.isEmpty {
            rendered = jobs
            filteredRendered = visibleJobs
            for job in page.jobs { update(job) }
            decorateKeyboardJob()
            return
        }
        rendered = jobs; filteredRendered = visibleJobs; renderedStoreError = error; controls.removeAll()
        let offset = force || removedCompletion ? CGPoint.zero : scroll.contentOffset
        stack.arrangedSubviews.forEach { stack.removeArrangedSubview($0); $0.removeFromSuperview() }
        if error != nil || visibleJobs.isEmpty {
            let label = UILabel(); label.text = error ?? L10n.get("transfer_empty")
            label.textColor = error != nil ? .systemRed : .secondaryLabel
            label.accessibilityIdentifier = error == nil ? "TransferEmpty" : "TransferStoreError"
            label.numberOfLines = 0; stack.addArrangedSubview(label)
        }
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .medium
        for job in page.jobs {
            let card = UIStackView(); card.axis = .vertical; card.spacing = 4
            card.isLayoutMarginsRelativeArrangement = true
            card.layoutMargins = UIEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
            card.backgroundColor = .tertiarySystemBackground; card.layer.cornerRadius = 8
            card.accessibilityIdentifier = "TransferCard-\(job.id)"
            let icon = UIImageView()
            icon.contentMode = .scaleAspectFit
            icon.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                icon.widthAnchor.constraint(equalToConstant: 15),
                icon.heightAnchor.constraint(equalToConstant: 15)
            ])
            let name = UILabel()
            name.numberOfLines = 1; name.lineBreakMode = .byTruncatingMiddle; name.font = .systemFont(ofSize: 12, weight: .medium)
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            // A bounded name and progress leave all applicable controls on the same row.
            let row = UIStackView(arrangedSubviews: [icon, name]); row.spacing = 8; row.alignment = .center
            let progress = UIProgressView(progressViewStyle: .default)
            progress.accessibilityIdentifier = "TransferProgress-\(job.id)"
            progress.widthAnchor.constraint(equalToConstant: 100).isActive = true
            row.addArrangedSubview(progress)
            let activity = UIActivityIndicatorView(style: .medium)
            activity.accessibilityIdentifier = "TransferActivity-\(job.id)"
            activity.hidesWhenStopped = true; row.addArrangedSubview(activity)
            func button(_ key: String, enabled: Bool = true, action: @escaping () -> Void) -> UIButton {
                let button = UIButton(type: .system); button.setTitle(L10n.get(key), for: .normal)
                button.titleLabel?.font = .systemFont(ofSize: 12)
                button.setContentCompressionResistancePriority(.required, for: .horizontal)
                button.accessibilityIdentifier = "\(key)-\(job.id)"; button.isEnabled = enabled
                button.addAction(UIAction { _ in action() }, for: .touchUpInside); row.addArrangedSubview(button)
                return button
            }
            let compact = button("transfer_compact") { [weak self] in self?.compact(job) }
            let pause = button("transfer_pause") { [weak self] in self?.control(job, .pause) }
            let resume = button("transfer_resume") { [weak self] in self?.control(job, .proceed) }
            let cancel = button("cancel") { [weak self] in self?.control(job, .cancel) }
            let openFolder = button("transfer_open_destination") { [weak self] in
                guard let self, let current = self.rendered.first(where: { $0.id == job.id }),
                      let url = current.destinationToOpen else { return }
                self.openDestinationRequested?(url)
            }
            openFolder.accessibilityIdentifier = "TransferOpenDestination-\(job.id)"
            let forget = button("transfer_forget") { [weak self] in self?.forget(job) }
            card.addArrangedSubview(row)
            let route = UILabel(); route.numberOfLines = 2; route.lineBreakMode = .byTruncatingMiddle; route.font = .systemFont(ofSize: 11); route.textColor = .secondaryLabel
            card.addArrangedSubview(route)
            let details = UILabel(); details.font = .systemFont(ofSize: 11); details.numberOfLines = 0; details.textColor = .secondaryLabel
            card.addArrangedSubview(details)
            let summary = UILabel(); summary.font = .systemFont(ofSize: 11); summary.numberOfLines = 0; summary.textColor = .secondaryLabel
            summary.accessibilityIdentifier = "TransferSummary-\(job.id)"; card.addArrangedSubview(summary)
            let error = UILabel(); error.numberOfLines = 0; error.font = .systemFont(ofSize: 11); error.text = L10n.get("transfer_failed_help"); card.addArrangedSubview(error)
            let report = UIButton(type: .system); report.setTitle(L10n.get("transfer_copy_details"), for: .normal)
            report.titleLabel?.font = .systemFont(ofSize: 12)
            report.contentHorizontalAlignment = .leading
            report.accessibilityIdentifier = "TransferCopyDetails-\(job.id)"
            report.accessibilityHint = L10n.get("transfer_details_paths")
            report.addAction(UIAction { [weak self, weak report] _ in
                guard let self, let current = self.rendered.first(where: { $0.id == job.id }) else { return }
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
                let counts = current.hasKnownTotal ? "\(current.bytes)/\(current.total) Bytes" : "—"
                let previousError = current.errorMessage.map { L10n.get("transfer_previous_error") + " " + $0 } ?? ""
                let details = self.description(current, uptime: ProcessInfo.processInfo.systemUptime,
                    blockers: current.pathBlockers(in: self.rendered))
                let description = "OpenCommander macOS \(version)\nID: \(current.id)\n" + L10n.get(current.statusKey) + "\n" + current.source + " → " + current.destination + "\n" + counts + "\n" + details + "\n" + previousError
                UIPasteboard.general.setItems([["public.utf8-plain-text": Data(description.utf8)]], options: [.localOnly: true])
                report?.setTitle(L10n.get("transfer_copied_feedback"), for: .normal)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak report] in
                    report?.setTitle(L10n.get("transfer_copy_details"), for: .normal)
                }
            }, for: .touchUpInside)
            card.addArrangedSubview(report)
            controls[job.id] = Controls(icon: icon, name: name, compact: compact, pause: pause, resume: resume, cancel: cancel,
                forget: forget, openFolder: openFolder, progress: progress, activity: activity, route: route, details: details, summary: summary, error: error, timestamp: formatter.string(from: job.created), report: report)
            update(job)
            stack.addArrangedSubview(card)
        }
        view.layoutIfNeeded()
        decorateKeyboardJob()
        let minimum = -scroll.adjustedContentInset.top
        let maximum = max(minimum, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        scroll.setContentOffset(CGPoint(x: 0, y: min(maximum, max(minimum, offset.y))), animated: false)
    }
    private func update(_ job: CommanderTransferCard) {
        guard let refs = controls[job.id] else { return }
        let (symbol, tint) = job.awaitsExternalSyncConfirmation
            ? ("exclamationmark.triangle.fill", UIColor.systemOrange) : statusVisual(for: job.state)
        refs.icon.image = UIImage(systemName: symbol)
        refs.icon.tintColor = tint
        refs.compact.setTitle(L10n.get(job.compact ? "transfer_details" : "transfer_compact"), for: .normal)
        refs.pause.isEnabled = [.running, .queued].contains(job.state) && job.requestedControl == nil
        refs.pause.isHidden = ![.running, .queued].contains(job.state)
        refs.resume.isEnabled = [.paused, .failed].contains(job.state)
        refs.resume.isHidden = ![.paused, .failed].contains(job.state)
        refs.cancel.isEnabled = job.canCancel && ![.completed, .cancelled].contains(job.state) && job.requestedControl != "cancel"
        refs.cancel.isHidden = [.completed, .cancelled].contains(job.state)
        refs.openFolder.isHidden = openDestinationRequested == nil || job.destinationToOpen == nil
        refs.forget.isHidden = !job.canForget
        refs.progress.progress = job.progressFraction
        refs.progress.progressTintColor = job.state == .failed ? .systemRed : job.state == .paused ? .systemOrange : .systemBlue
        refs.progress.isHidden = job.progressPercentage == nil
        if job.indeterminate { refs.activity.startAnimating() } else { refs.activity.stopAnimating() }
        refs.activity.accessibilityLabel = L10n.get(job.statusKey)
        refs.progress.accessibilityLabel = L10n.get(job.isDeletion ? "transfer_processed" : job.showsOverallProgress ? "transfer_overall" : job.isChecking ? "transfer_checked" : "transfer_copied")
        refs.progress.accessibilityValue = job.progressPercentage
        refs.route.isHidden = job.compact; refs.details.isHidden = job.compact
        refs.route.text = job.routeDescription
        refs.route.accessibilityLabel = job.routeDescription
        refs.report.isHidden = job.compact
        let readOnlyDeletion = job.isDeletion && job.state == .failed && job.failure?.isReadOnlyFileSystem == true
        refs.error.isHidden = job.errorMessage == nil ||
            (job.compact && !job.needsReconnect && job.failedTargetReadbackPath == nil && !readOnlyDeletion)
        refs.error.text = job.errorMessage.map { L10n.get("transfer_previous_error") + " " + $0 }
        refs.error.textColor = .systemRed
        if let notice = job.completionNotice {
            refs.error.isHidden = false
            refs.error.text = notice
            refs.error.textColor = .systemOrange
        } else if job.engine == "nas-exclusive", job.staging != nil,
                  [.paused, .cancelled, .failed].contains(job.state), job.filePayloadDiscarded != true {
            refs.error.isHidden = false
            refs.error.text = L10n.get("transfer_target_partial") + (refs.error.text.map { "\n" + $0 } ?? "")
            refs.error.textColor = .systemOrange
        }
        updateDetails(job, controls: refs)
    }
    private func updateDetails(_ job: CommanderTransferCard, controls refs: Controls) {
        let uptime = ProcessInfo.processInfo.systemUptime
        if let observation = job.rateObservation {
            var estimator = rateEstimators[job.id] ?? TransferRateEstimator()
            rateEstimates[job.id] = estimator.observe(observation, uptime: uptime,
                writingCloudDestination: job.writingCloudDestination)
            rateEstimators[job.id] = estimator
        } else {
            rateEstimates[job.id] = nil
            rateEstimators[job.id] = nil
        }
        let blockers = job.pathBlockers(in: rendered)
        let waiting = blockers.map { L10n.get("transfer_waiting_for_jobs", $0.names) }
        let intervention = blockers?.awaitsIntervention == true ? L10n.get("transfer_resolve_paused_blockers") : nil
        let summary = description(job, uptime: uptime, blockers: blockers)
        let details = refs.timestamp + "\n" + summary
        let previousError = job.errorMessage.map { L10n.get("transfer_previous_error") + " " + $0 } ?? ""
        let accessibilityValue = job.routeDescription + "\n" + summary + "\n" + previousError
        let header = job.displayName + " · " + L10n.get(job.statusKey) + " · " + job.progressDescription
        let headerBlockers = job.compact ? waiting : nil
        let title = [header, headerBlockers].compactMap { $0 }.joined(separator: "\n")
        refs.name.numberOfLines = headerBlockers == nil ? 1 : 0
        refs.name.lineBreakMode = headerBlockers == nil ? .byTruncatingMiddle : .byWordWrapping
        if refs.name.text != title { refs.name.text = title }
        let compactSummary = intervention ?? job.directoryCheckDescription(uptime: uptime)
        if refs.summary.text != compactSummary { refs.summary.text = compactSummary }
        refs.summary.isHidden = !job.compact || compactSummary == nil
        if refs.details.text != details { refs.details.text = details }
        if refs.name.accessibilityValue != accessibilityValue { refs.name.accessibilityValue = accessibilityValue }
    }
    private func description(_ job: CommanderTransferCard, uptime: TimeInterval,
                             blockers: (names: String, awaitsIntervention: Bool)?) -> String {
        let german = L10n.currentLanguage.hasPrefix("de")
        let elapsed = job.activeElapsed(uptime: uptime)
        let copiedBytes = job.hasKnownTotal || job.bytes > 0 ? L10n.fileSize(job.bytes) : "—"
        let totalBytes = job.hasKnownTotal ? L10n.fileSize(job.total) : "—"
        var text = L10n.get(job.statusKey) + " · " + job.progressDescription + "\n" +
            L10n.get(job.isChecking ? "transfer_already_copied" : "transfer_copied") + ": " + copiedBytes + " / " + totalBytes
        if let notice = job.completionNotice { text += "\n" + notice }
        if job.isDeletion { text = L10n.get(job.statusKey) + "\n" + job.routeDescription }
        if let blockers {
            text += "\n" + L10n.get("transfer_waiting_for_jobs", blockers.names)
            if blockers.awaitsIntervention { text += "\n" + L10n.get("transfer_resolve_paused_blockers") }
        }
        if job.isChecking && (job.checkingTotal ?? 0) > 0 {
            text += "\n" + L10n.get(job.showsOverallProgress ? "transfer_check_progress" : "transfer_checked") + ": " + job.checkingQuantityDescription
            text += " (\(Int(job.checkingFraction * 100))%)"
        }
        if let directoryCheck = job.directoryCheckDescription(uptime: uptime) { text += "\n" + directoryCheck }
        text += "\n" + L10n.get("transfer_active_time") + ": " + CommanderDuration.format(elapsed, german: german)
        if !job.isDeletion {
            let files: String
            if job.state == .running, job.workPhase == .planning, let planned = job.plannedFiles {
                files = "\(planned) / —"
            } else if let total = job.filesTotal, let done = job.filesDone, total >= 0, done >= 0, done <= total {
                files = "\(done) / \(total)"
            } else if job.filesTotal == nil, let done = job.filesDone, done >= 0 {
                files = "\(done) / —"
            } else { files = "—" }
            let estimate = rateEstimates[job.id]
            let speed = estimate.map {
                L10n.fileSize(Int64(min(Double(Int64.max / 2), $0.bytesPerSecond))) + "/s"
            } ?? "—"
            let remaining = estimate?.remaining.map { "≈ " + CommanderDuration.format($0, german: german) } ?? "—"
            text += "\n" + L10n.get("transfer_files") + ": " + files
            text += " · " + L10n.get("transfer_speed") + ": " + speed
            text += " · " + L10n.get("transfer_remaining") + ": " + remaining
        }
        if job.state == .cancelled, job.filePayloadDiscarded != true, let staging = job.staging {
            text += "\n" + L10n.get(job.isDeletion ? "transfer_delete_retained" : "transfer_partial_location", staging)
        }
        if let requested = job.controlRequestedAt, job.requestedControl != nil {
            text += "\n" + L10n.get("transfer_control_wait") + ": " + CommanderDuration.format(max(0, Date().timeIntervalSince(requested)), german: german) + "\n" + L10n.get("transfer_control_pending_help")
        }
        return text
    }
}
#endif
