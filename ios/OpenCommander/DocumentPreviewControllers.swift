import UIKit
import QuickLook
#if targetEnvironment(macCatalyst)
import Darwin
#endif

final class PreviewDownloadLifetime {
    let cleanup: (() -> Void)?
    init(_ cleanup: (() -> Void)?) { self.cleanup = cleanup }
    deinit { cleanup?() }
}

final class OwnedDocumentPreviewController: QLPreviewController {
    var releaseDownload: (() -> Void)?
    deinit { releaseDownload?() }
}

#if targetEnvironment(macCatalyst)
typealias TextPreviewDeleteAction = @MainActor (@escaping (Bool) -> Void) -> Void

final class BoundedTextPreviewController: UIViewController {
    var releaseDownload: (() -> Void)?
    deinit {
        readCancellation.cancel()
        loadTimeout?.cancel()
        releaseDownload?()
    }
    private let fileURL: URL
    private let openExternally: (() -> Void)?
    private let deletionTitle: String
    private let prepareDeletion: (() -> TextPreviewDeleteAction?)?
    private var deleteEntry: TextPreviewDeleteAction?
    private let readCancellation = FileOperationCancellation()
    private var loadTimeout: DispatchWorkItem?
    private let status = UILabel()
    private let trashButton = UIButton(type: .system)
    private var deletionInProgress = false
    init(url: URL, name: String, openExternally: (() -> Void)?, deletionTitle: String,
         prepareDeletion: (() -> TextPreviewDeleteAction?)?) {
        fileURL = url
        self.openExternally = openExternally
        self.deletionTitle = deletionTitle
        self.prepareDeletion = prepareDeletion
        super.init(nibName: nil, bundle: nil)
        title = name
        modalPresentationStyle = .formSheet
        preferredContentSize = CGSize(width: 800, height: 600)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var canBecomeFirstResponder: Bool { true }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { stopReading() }
    }
    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(closePreview))]
    }
    private func stopReading() {
        readCancellation.cancel()
        loadTimeout?.cancel()
        loadTimeout = nil
    }
    @objc private func closePreview() {
        stopReading()
        dismiss(animated: true)
    }
    @objc private func openOutsidePreview() {
        guard !deletionInProgress else { return }
        stopReading()
        dismiss(animated: true, completion: openExternally)
    }
    @objc private func confirmTrash() {
        guard !deletionInProgress, let deleteEntry else { return }
        let confirmation = UIAlertController(title: deletionTitle, message: title, preferredStyle: .alert)
        confirmation.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        confirmation.addAction(UIAlertAction(title: deletionTitle, style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.deletionInProgress = true
            self.trashButton.isEnabled = false
            self.status.text = L10n.get("transfer_delete_queued")
            deleteEntry { [weak self] succeeded in
                DispatchQueue.main.async {
                    guard let self, self.presentingViewController != nil, !self.isBeingDismissed else { return }
                    self.deletionInProgress = false
                    self.trashButton.isEnabled = true
                    if succeeded { self.closePreview() }
                    else { self.status.text = String(format: L10n.get("error_prefix"), self.deletionTitle) }
                }
            }
        })
        present(confirmation, animated: true)
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let heading = UILabel()
        heading.text = title
        heading.font = .preferredFont(forTextStyle: .headline)
        status.numberOfLines = 0
        status.text = L10n.get("file_opening")
        status.accessibilityIdentifier = "TextPreviewStatus"
        let content = UITextView()
        content.isEditable = false
        content.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        content.accessibilityIdentifier = "TextPreviewContent"
        let close = UIButton(type: .system)
        close.setTitle(L10n.get("settings_done"), for: .normal)
        close.accessibilityIdentifier = "TextPreviewClose"
        close.addTarget(self, action: #selector(closePreview), for: .touchUpInside)
        let actions = UIStackView(arrangedSubviews: [close])
        actions.spacing = 12
        if openExternally != nil {
            let open = UIButton(type: .system)
            open.setTitle(L10n.get("open"), for: .normal)
            open.accessibilityIdentifier = "TextPreviewOpenExternal"
            open.addTarget(self, action: #selector(openOutsidePreview), for: .touchUpInside)
            actions.insertArrangedSubview(open, at: 0)
        }
        if prepareDeletion != nil {
            trashButton.setTitle(deletionTitle, for: .normal)
            trashButton.tintColor = .systemRed
            trashButton.accessibilityIdentifier = "TextPreviewTrash"
            trashButton.isEnabled = false
            trashButton.addTarget(self, action: #selector(confirmTrash), for: .touchUpInside)
            actions.insertArrangedSubview(trashButton, at: actions.arrangedSubviews.count - 1)
        }
        let stack = UIStackView(arrangedSubviews: [heading, status, content, actions])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -20)
        ])
        let url = fileURL
        let prepareDeletion = self.prepareDeletion
        let cancellation = readCancellation
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.loadTimeout != nil else { return }
            self.stopReading()
            self.status.text = L10n.get("text_preview_timeout")
        }
        loadTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: timeout)
        // Keep provider/archive leases alive even if the dialog closes while
        // a background read is still in progress.
        let lease = releaseDownload
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak content] in
            var deletion: TextPreviewDeleteAction?
            let result = withExtendedLifetime(lease) {
                Result {
                    try cancellation.check()
                    deletion = prepareDeletion?()
                    return try BoundedTextPreviewLoader.load(at: url, checkCancellation: cancellation.check)
                }
            }
            let verifiedDeletion = deletion
            DispatchQueue.main.async { [weak self, weak content] in
                guard let self, let content, !cancellation.isCancelled, !self.deletionInProgress else { return }
                self.loadTimeout?.cancel()
                self.loadTimeout = nil
                self.deleteEntry = verifiedDeletion
                self.trashButton.isEnabled = verifiedDeletion != nil
                switch result {
                case .success(.text(let text, let truncated)):
                    content.text = text
                    self.status.text = truncated ? L10n.get("text_preview_truncated") : L10n.get("text_preview_readonly")
                case .success(.unsupported): self.status.text = L10n.get("text_preview_unsupported")
                case .failure(let error): self.status.text = HistoryFailure.presentation(error)
                }
            }
        }
    }
}
#endif
