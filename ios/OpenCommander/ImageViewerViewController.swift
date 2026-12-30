import UIKit
import ImageIO
import UniformTypeIdentifiers
import AVKit
import QuickLookThumbnailing

enum ImageViewerItem {
    case local(FileEntry), online(OneDriveItem)
    var name: String {
        switch self {
        case .local(let entry): return entry.name()
        case .online(let item): return item.name
        }
    }
    var canDelete: Bool {
        if case .local(let entry) = self { return entry.isPhysical() }
        return true
    }
}

final class ImageViewerViewController: UIViewController {
    var releaseDownload: (() -> Void)?
    deinit { releaseDownload?() }
    private enum Media { case image(UIImage), playback(URL, PreviewTemporaryFiles) }
    private var entries: [ImageViewerItem]
    var deleteEntry: ((ImageViewerItem, @escaping (Bool) -> Void) -> Void)?
    var downloadOnline: ((OneDriveItem, @escaping OnlinePreviewLimits.Progress) async throws -> URL)?
    var deletionTitle = L10n.get("move_to_trash")
    private var deletionInProgress = false
    private let deleteButton = UIButton(type: .system)
    private var index: Int
    private var loadGeneration = 0
    private let imageView = UIImageView()
    private let titleLabel = UILabel()
    private let pageLabel = UILabel()
    private let errorLabel = UILabel()
    private let loadingIndicator = UIActivityIndicatorView(style: .large)
    private let downloadProgressLabel = UILabel()
    private let cancelDownloadButton = UIButton(type: .system)
    private let retryButton = UIButton(type: .system)
    private var readCoordinator: NSFileCoordinator?
    private var readCancellation: FileOperationCancellation?
    private var vectorPreviewRequest: QLThumbnailGenerator.Request?
    private let playerController = AVPlayerViewController()
#if targetEnvironment(macCatalyst)
    private lazy var transport = VideoTransport(controller: playerController) { [weak self] in self?.togglePlayback() }
    private var playerBottom: NSLayoutConstraint!
#endif
    private var playerStatus: NSKeyValueObservation?
    private var playbackFiles: PreviewTemporaryFiles?
    private var playbackDownload: PreviewDownloadLifetime?
    private var downloadTask: Task<Void, Never>?

    init(entries: [ImageViewerItem], initialIndex: Int) {
        self.entries = entries
        self.index = initialIndex
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.accessibilityIdentifier = "ImageViewer"

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.isUserInteractionEnabled = true
        imageView.isAccessibilityElement = true
        imageView.accessibilityIdentifier = "ImageViewerImage"
        view.addSubview(imageView)

        errorLabel.translatesAutoresizingMaskIntoConstraints = false
        errorLabel.textColor = .white
        errorLabel.font = .systemFont(ofSize: 16)
        errorLabel.textAlignment = .center
        errorLabel.numberOfLines = 0
        errorLabel.isHidden = true
        errorLabel.accessibilityIdentifier = "ImageViewerError"
        view.addSubview(errorLabel)

        loadingIndicator.translatesAutoresizingMaskIntoConstraints = false
        loadingIndicator.color = .white
        loadingIndicator.accessibilityLabel = L10n.get("image_loading")
        loadingIndicator.accessibilityIdentifier = "ImageViewerLoading"
        view.addSubview(loadingIndicator)
        setLoadingIndicator(visible: false)
        downloadProgressLabel.translatesAutoresizingMaskIntoConstraints = false
        downloadProgressLabel.textColor = .white
        downloadProgressLabel.accessibilityIdentifier = "ImageViewerDownloadProgress"
        downloadProgressLabel.isHidden = true
        view.addSubview(downloadProgressLabel)
        cancelDownloadButton.translatesAutoresizingMaskIntoConstraints = false
        cancelDownloadButton.setTitle(L10n.get("cancel"), for: .normal)
        cancelDownloadButton.accessibilityIdentifier = "ImageViewerCancelDownload"
        cancelDownloadButton.addTarget(self, action: #selector(cancelDownload), for: .touchUpInside)
        view.addSubview(cancelDownloadButton)
        finishDownload()
        retryButton.translatesAutoresizingMaskIntoConstraints = false
        retryButton.setTitle(L10n.get("directory_retry"), for: .normal)
        retryButton.accessibilityIdentifier = "ImageViewerRetry"
        retryButton.addTarget(self, action: #selector(retryImage), for: .touchUpInside)
        retryButton.isHidden = true
        view.addSubview(retryButton)

        let header = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)

        let closeButton = UIButton(type: .system)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setTitle("×", for: .normal)
        closeButton.setTitleColor(.white, for: .normal)
        closeButton.titleLabel?.font = .systemFont(ofSize: 32, weight: .light)
        closeButton.accessibilityIdentifier = "ImageViewerClose"
        closeButton.accessibilityLabel = L10n.get("cancel")
        closeButton.addTarget(self, action: #selector(closeViewer), for: .touchUpInside)
        header.contentView.addSubview(closeButton)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 15, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.accessibilityIdentifier = "ImageViewerTitle"
        header.contentView.addSubview(titleLabel)

        pageLabel.translatesAutoresizingMaskIntoConstraints = false
        pageLabel.textColor = .white
        pageLabel.font = .monospacedDigitSystemFont(ofSize: 14, weight: .regular)
        pageLabel.textAlignment = .center
        pageLabel.accessibilityIdentifier = "ImageViewerPage"
        header.contentView.addSubview(pageLabel)

        deleteButton.setImage(UIImage(systemName: "trash"), for: .normal)
        deleteButton.tintColor = .white
        deleteButton.accessibilityIdentifier = "MediaDelete"
        deleteButton.accessibilityLabel = deletionTitle
        deleteButton.addTarget(self, action: #selector(confirmDeleteMedia), for: .touchUpInside)
        deleteButton.isHidden = deleteEntry == nil

        let navigation = UIStackView()
        navigation.axis = .horizontal
        navigation.translatesAutoresizingMaskIntoConstraints = false
        navigation.addArrangedSubview(deleteButton)
        deleteButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        for (symbol, action, identifier) in [("chevron.left", #selector(previousMedia), "MediaPrevious"),
                                             ("chevron.right", #selector(nextMedia), "MediaNext")] {
            let button = UIButton(type: .system)
            button.setImage(UIImage(systemName: symbol), for: .normal)
            button.tintColor = .white
            button.accessibilityIdentifier = identifier
            button.accessibilityLabel = L10n.get(identifier == "MediaPrevious" ? "back" : "forward")
            button.addTarget(self, action: action, for: .touchUpInside)
            button.widthAnchor.constraint(equalToConstant: 44).isActive = true
            navigation.addArrangedSubview(button)
        }
        header.contentView.addSubview(navigation)
        NSLayoutConstraint.activate([
            navigation.trailingAnchor.constraint(equalTo: pageLabel.leadingAnchor, constant: -8),
            navigation.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            navigation.heightAnchor.constraint(equalToConstant: 44),
            navigation.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 8)])
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            header.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 56),

            closeButton.leadingAnchor.constraint(equalTo: header.contentView.leadingAnchor, constant: 4),
            closeButton.bottomAnchor.constraint(equalTo: header.contentView.bottomAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 56),
            closeButton.heightAnchor.constraint(equalToConstant: 56),

            titleLabel.leadingAnchor.constraint(equalTo: closeButton.trailingAnchor, constant: 4),
            titleLabel.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            pageLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 8),
            pageLabel.trailingAnchor.constraint(equalTo: header.contentView.trailingAnchor, constant: -12),
            pageLabel.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            pageLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 54),

            imageView.topAnchor.constraint(equalTo: header.bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            imageView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            imageView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            errorLabel.centerXAnchor.constraint(equalTo: imageView.centerXAnchor),
            errorLabel.centerYAnchor.constraint(equalTo: imageView.centerYAnchor),
            errorLabel.leadingAnchor.constraint(greaterThanOrEqualTo: imageView.leadingAnchor, constant: 24),
            errorLabel.trailingAnchor.constraint(lessThanOrEqualTo: imageView.trailingAnchor, constant: -24),
            loadingIndicator.centerXAnchor.constraint(equalTo: imageView.centerXAnchor),
            loadingIndicator.centerYAnchor.constraint(equalTo: imageView.centerYAnchor, constant: -60),
            downloadProgressLabel.centerXAnchor.constraint(equalTo: loadingIndicator.centerXAnchor),
            downloadProgressLabel.topAnchor.constraint(equalTo: loadingIndicator.bottomAnchor, constant: 8),
            cancelDownloadButton.centerXAnchor.constraint(equalTo: loadingIndicator.centerXAnchor),
            cancelDownloadButton.topAnchor.constraint(equalTo: downloadProgressLabel.bottomAnchor, constant: 8),
            retryButton.topAnchor.constraint(equalTo: errorLabel.bottomAnchor, constant: 16),
            retryButton.centerXAnchor.constraint(equalTo: imageView.centerXAnchor)
        ])
        addChild(playerController)
        playerController.view.accessibilityIdentifier = "MediaPlayback"
        playerController.view.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(playerController.view, aboveSubview: imageView)
        let bottom = playerController.view.bottomAnchor.constraint(equalTo: imageView.bottomAnchor)
#if targetEnvironment(macCatalyst)
        playerBottom = bottom
        transport.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(transport)
        NSLayoutConstraint.activate([
            transport.bottomAnchor.constraint(equalTo: imageView.bottomAnchor),
            transport.leadingAnchor.constraint(equalTo: imageView.leadingAnchor),
            transport.trailingAnchor.constraint(equalTo: imageView.trailingAnchor),
            transport.heightAnchor.constraint(equalToConstant: 44)])
#endif
        NSLayoutConstraint.activate([
            playerController.view.topAnchor.constraint(equalTo: imageView.topAnchor),
            bottom,
            playerController.view.leadingAnchor.constraint(equalTo: imageView.leadingAnchor),
            playerController.view.trailingAnchor.constraint(equalTo: imageView.trailingAnchor)])
        playerController.didMove(toParent: self)
        playerController.view.isHidden = true
        view.bringSubviewToFront(errorLabel)
        view.bringSubviewToFront(loadingIndicator)
        view.bringSubviewToFront(downloadProgressLabel)
        view.bringSubviewToFront(cancelDownloadButton)
        view.bringSubviewToFront(retryButton)

        let swipeLeft = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
        swipeLeft.direction = .left
        imageView.addGestureRecognizer(swipeLeft)
        let swipeRight = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
        swipeRight.direction = .right
        imageView.addGestureRecognizer(swipeRight)

        showCurrentImage()
    }

    @objc private func closeViewer() {
        guard !deletionInProgress else { return }
        cancelCurrentLoad()
        dismiss(animated: true)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        cancelCurrentLoad()
    }

    @objc private func cancelDownload() {
        guard downloadTask != nil, !deletionInProgress else { return }
        cancelCurrentLoad()
        setLoadingIndicator(visible: false)
        errorLabel.text = L10n.get("history_error_cancelled")
        errorLabel.isHidden = false
        retryButton.isHidden = false
        becomeFirstResponder()
    }

    private func cancelCurrentLoad() {
        stopPlayback()
        downloadTask?.cancel()
        finishDownload()
        if let vectorPreviewRequest { QLThumbnailGenerator.shared.cancel(vectorPreviewRequest) }
        vectorPreviewRequest = nil
        loadGeneration += 1
        readCancellation?.cancel()
        readCancellation = nil
        readCoordinator?.cancel()
        readCoordinator = nil
    }

    private func setLoadingIndicator(visible: Bool) {
        loadingIndicator.isAccessibilityElement = visible
        loadingIndicator.accessibilityElementsHidden = !visible
        if visible { loadingIndicator.startAnimating() }
        else { loadingIndicator.stopAnimating() }
    }

    private func setDownloadCancelButton(visible: Bool) {
        cancelDownloadButton.isHidden = !visible
        cancelDownloadButton.isAccessibilityElement = visible
        cancelDownloadButton.accessibilityElementsHidden = !visible
    }

    private func finishDownload() {
        downloadTask = nil
        downloadProgressLabel.text = nil
        downloadProgressLabel.isHidden = true
        downloadProgressLabel.isAccessibilityElement = false
        setDownloadCancelButton(visible: false)
    }

    private func showPreparationTimeout() {
        cancelCurrentLoad()
        playerController.view.isHidden = true
        setLoadingIndicator(visible: false)
        errorLabel.text = L10n.get("preview_preparation_timeout")
        errorLabel.isHidden = false
        retryButton.isHidden = false
    }

    @objc private func retryImage() { showCurrentImage() }
    private func stopPlayback() {
#if targetEnvironment(macCatalyst)
        transport.detach()
        playerBottom?.constant = 0
#endif
        playerController.player?.pause()
        playerController.player = nil
        playerStatus = nil
        playbackFiles = nil
        playbackDownload = nil
    }
    override var canBecomeFirstResponder: Bool { true }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }
    override var keyCommands: [UIKeyCommand]? {
        let commands = [UIKeyCommand(input: UIKeyCommand.inputLeftArrow, modifierFlags: [], action: #selector(previousMedia)),
         UIKeyCommand(input: UIKeyCommand.inputRightArrow, modifierFlags: [], action: #selector(nextMedia)),
         UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(closeViewer)),
         UIKeyCommand(input: " ", modifierFlags: [], action: #selector(togglePlayback))]
        commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return commands
    }
    @objc private func previousMedia() { advanceMedia(-1) }
    @objc private func nextMedia() { advanceMedia(1) }
    @objc private func togglePlayback() {
        guard let player = playerController.player else { return }
        if player.timeControlStatus == .playing || player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
            player.pause()
        } else {
            if MediaPlaybackPolicy.shouldRestart(position: player.currentTime().seconds,
                duration: player.currentItem?.duration.seconds ?? .nan) {
                // No delayed completion may restart an old player after Next
                // or Close; AVPlayer queues play behind this seek itself.
                player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            }
            player.play()
        }
    }
    private func advanceMedia(_ amount: Int) {
        guard !deletionInProgress else { return }
        guard entries.indices.contains(index + amount) else { return }
        index += amount
        showCurrentImage()
    }

    @objc private func handleSwipe(_ recognizer: UISwipeGestureRecognizer) {
        guard !deletionInProgress else { return }
        let requested = index + (recognizer.direction == .left ? 1 : -1)
        guard entries.indices.contains(requested) else { return }
        index = requested
        showCurrentImage()
    }

    @objc private func confirmDeleteMedia() {
        guard !deletionInProgress, let deleteEntry, entries.indices.contains(index) else { return }
        let entry = entries[index]
        let confirmation = UIAlertController(title: deletionTitle, message: FileConfirmationSummary.name(entry.name), preferredStyle: .alert)
        confirmation.addAction(UIAlertAction(title: L10n.get("cancel"), style: .cancel))
        confirmation.addAction(UIAlertAction(title: deletionTitle, style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.deletionInProgress = true; self.deleteButton.isEnabled = false
            self.cancelCurrentLoad()
            self.setLoadingIndicator(visible: true)
            deleteEntry(entry) { [weak self] succeeded in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.deletionInProgress = false
                    if succeeded { self.entries.remove(at: self.index) }
                    if self.entries.isEmpty { self.closeViewer() }
                    else { self.index = min(self.index, self.entries.count - 1); self.showCurrentImage() }
                }
            }
        })
        present(confirmation, animated: true)
    }
    private func showCurrentImage() {
        let entry = entries[index]
        deleteButton.isEnabled = !deletionInProgress && entry.canDelete
        cancelCurrentLoad()
        playerController.view.isHidden = true
        titleLabel.text = entry.name
        pageLabel.text = "\(index + 1) / \(entries.count)"
        imageView.accessibilityLabel = entry.name
        imageView.image = nil
        errorLabel.isHidden = true
        retryButton.isHidden = true
        let generation = loadGeneration
        switch entry {
        case .local(let file):
            render(file, generation: generation)
        case .online(let item):
            loadingIndicator.accessibilityLabel = L10n.get("remote_download_phase")
            guard let downloadOnline else {
                setLoadingIndicator(visible: false)
                errorLabel.text = L10n.get("media_load_failed")
                errorLabel.isHidden = false
                return
            }
            setLoadingIndicator(visible: true)
            setDownloadCancelButton(visible: true)
            downloadTask = Task { [weak self] in
                do {
                    let url = try await downloadOnline(item) { [weak self] done, total in
                        guard total > 0 else { return }
                        Task { @MainActor [weak self] in
                            guard let self, self.loadGeneration == generation, self.downloadTask != nil else { return }
                            let fraction = min(0.99, Double(done) / Double(total))
                            self.downloadProgressLabel.text = "\(L10n.get("remote_download_phase")) · \(fraction.formatted(.percent.precision(.fractionLength(0))))"
                            self.downloadProgressLabel.isHidden = false
                            self.downloadProgressLabel.isAccessibilityElement = true
                        }
                    }
                    let lifetime = PreviewDownloadLifetime {
                        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                    }
                    guard !Task.isCancelled, let self, self.loadGeneration == generation else { return }
                    self.finishDownload()
                    self.render(FileEntry(url: url, parent: nil), generation: generation, download: lifetime)
                } catch {
                    guard !Task.isCancelled, let self, self.loadGeneration == generation else { return }
                    self.finishDownload()
                    self.setLoadingIndicator(visible: false)
                    self.errorLabel.text = HistoryFailure.presentation(error)
                    self.errorLabel.isHidden = false
                    self.retryButton.isHidden = false
                }
            }
        }
    }

    private func render(_ entry: FileEntry, generation: Int, download: PreviewDownloadLifetime? = nil) {
        loadingIndicator.accessibilityLabel = L10n.get(entry.mimeType().hasPrefix("video/") ? "preview" : "image_loading")
        setLoadingIndicator(visible: true)
        let coordinator = NSFileCoordinator()
        let cancellation = FileOperationCancellation()
        readCoordinator = coordinator
        readCancellation = cancellation
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, self.loadGeneration == generation, self.readCoordinator != nil else { return }
            self.showPreparationTimeout()
        }
        let scale = UIScreen.main.scale
        let maximumPixelSize = max(UIScreen.main.bounds.width, UIScreen.main.bounds.height) * scale * 2

        if entry.mimeType() == "image/svg+xml", entry.isPhysical() {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let files = PreviewTemporaryFiles()
                let snapshot = Result { try ImagePreviewLoader.vectorSnapshot(at: entry.url,
                    coordinator: coordinator, checkCancellation: cancellation.check, temporaryRoot: files.retainCreatedRoot) }
                withExtendedLifetime(download) {}
                DispatchQueue.main.async {
                    guard let self, self.loadGeneration == generation else { return }
                    do {
                        let request = QLThumbnailGenerator.Request(fileAt: try snapshot.get(),
                            size: CGSize(width: min(2048, maximumPixelSize), height: min(2048, maximumPixelSize)), scale: 1, representationTypes: .thumbnail)
                        self.vectorPreviewRequest = request
                        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self, files] representation, error in
                            withExtendedLifetime(files) {
                                DispatchQueue.main.async {
                                    guard let self, self.loadGeneration == generation else { return }
                                    self.vectorPreviewRequest = nil; self.readCoordinator = nil
                                    self.readCancellation = nil
                                    self.setLoadingIndicator(visible: false)
                                    if let representation { self.imageView.image = representation.uiImage }
                                    else {
                                        self.errorLabel.text = error?.localizedDescription ?? L10n.get("preview_unavailable")
                                        self.errorLabel.isHidden = false; self.retryButton.isHidden = false
                                    }
                                }
                            }
                        }
                    } catch {
                        self.readCoordinator = nil; self.setLoadingIndicator(visible: false)
                        self.readCancellation = nil
                        self.errorLabel.text = (error as? ImagePreviewLoader.PreviewError) == .tooLarge
                            ? L10n.get("image_too_large") : String(format: L10n.get("image_read_error"), error.localizedDescription)
                        self.errorLabel.isHidden = false; self.retryButton.isHidden = false
                    }
                }
            }
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let result: Result<Media, Error> = autoreleasepool {
                let files = PreviewTemporaryFiles()
                return Result {
                    try cancellation.check()
                    if !entry.mimeType().hasPrefix("image/") {
                        var error: NSError?
                        var prepared: Result<URL, Error>?
                        coordinator.coordinate(readingItemAt: entry.url, options: .withoutChanges, error: &error) { url in
                            prepared = Result {
                                try entry.materializedURLForOpening(sourceURL: url, checkCancellation: cancellation.check,
                                    temporaryRoot: files.retainCreatedRoot)
                            }
                        }
                        if let error { throw error }
                        guard let prepared else { throw CocoaError(.fileReadUnknown) }
                        return .playback(try prepared.get(), files)
                    }
                    let image = try ImagePreviewLoader.load(at: entry.url,
                        maximumPixelSize: Int(maximumPixelSize), coordinator: coordinator, preflightSource: entry.isPhysical(),
                        checkCancellation: cancellation.check, prepareURL: {
                        try entry.materializedURLForOpening(sourceURL: $0, checkCancellation: cancellation.check,
                            temporaryRoot: files.retainCreatedRoot)
                    })
                    return .image(UIImage(cgImage: image))
                }
            }
            DispatchQueue.main.async { [weak self, download] in
                guard let self, self.loadGeneration == generation else { return }
                self.readCoordinator = nil
                self.readCancellation = nil
                self.errorLabel.isHidden = true
                switch result {
                case .success(.image(let image)):
                    self.setLoadingIndicator(visible: false)
                    self.imageView.image = image
                case .success(.playback(let url, let files)):
                    let isVideo = entry.mimeType().hasPrefix("video/")
                    let item = AVPlayerItem(url: url)
                    let player = AVPlayer(playerItem: item)
                    self.playerController.player = player
                    self.playbackFiles = files
                    self.playbackDownload = download
                    // Audio also needs visible play/pause/seek controls. Images
                    // never reach this branch and keep the player hidden.
                    self.playerController.showsPlaybackControls = true
                    self.playerStatus = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                        DispatchQueue.main.async {
                            guard let self, self.loadGeneration == generation,
                                  self.playerController.player?.currentItem === item else { return }
                            switch item.status {
                            case .readyToPlay:
                                self.setLoadingIndicator(visible: false)
#if targetEnvironment(macCatalyst)
                                if isVideo {
                                    self.transport.attach(player)
                                    self.playerBottom.constant = self.transport.isHidden ? 0 : -44
                                }
#endif
                                self.playerController.view.isHidden = false
                            case .failed:
                                self.stopPlayback()
                                self.playerController.view.isHidden = true
                                self.setLoadingIndicator(visible: false)
                                self.errorLabel.text = L10n.get("media_load_failed")
                                self.errorLabel.isHidden = false
                                self.retryButton.isHidden = false
                            default: break
                            }
                        }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self, weak item] in
                        guard let self, let item, self.loadGeneration == generation,
                              self.playerController.player?.currentItem === item, item.status == .unknown else { return }
                        self.showPreparationTimeout()
                    }
                    player.play()
                case .failure(let error):
                    self.setLoadingIndicator(visible: false)
                    if let previewError = error as? ImagePreviewLoader.PreviewError {
                        switch previewError {
                        case .invalidImage: self.errorLabel.text = L10n.get("image_invalid")
                        case .tooLarge: self.errorLabel.text = L10n.get("image_too_large")
                        case .unsupportedFile: self.errorLabel.text = L10n.get("image_unsupported_file")
                        }
                    } else if (error as NSError).domain == "NSFileProviderErrorDomain" {
                        self.errorLabel.text = String(format: L10n.get("image_provider_error"), (error as NSError).code)
                    } else {
                        self.errorLabel.text = String(format: L10n.get("image_read_error"), error.localizedDescription)
                    }
                    self.errorLabel.isHidden = false
                    self.retryButton.isHidden = false
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.loadGeneration == generation, self.readCoordinator != nil else { return }
            self.errorLabel.text = L10n.get("image_waiting")
            self.errorLabel.isHidden = false
        }
    }
}

#if targetEnvironment(macCatalyst)
/// Track clicks and drags share a coordinate system, including the two ends.
/// VoiceOver and keyboard adjustments still use UISlider's valueChanged event.
private final class VideoTimeline: UISlider {
    private func update(_ touch: UITouch) {
        let track = trackRect(forBounds: bounds)
        guard track.width > 0 else { return }
        let x = (touch.location(in: self).x - track.minX) / track.width
        let fraction = Float(min(1, max(0, x)))
        guard fraction != value else { return }
        value = fraction
        sendActions(for: .valueChanged)
    }
    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        update(touch)
        return true
    }
    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        update(touch)
        return true
    }
    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        if let touch { update(touch) }
    }
}

private final class VideoTransport: UIStackView {
    private let timeline = VideoTimeline()
    private let position = UILabel(), length = UILabel()
    private let play = UIButton(type: .system), sound = UIButton(type: .system)
    private let controls = UIButton(type: .system)
    private weak var controller: AVPlayerViewController?
    private var observation: (player: AVPlayer, token: Any)?
    private var seekID: UUID?
    private let german = L10n.resolvedLanguage(L10n.currentLanguage) == "de"

    init(controller: AVPlayerViewController, toggle: @escaping () -> Void) {
        super.init(frame: .zero)
        self.controller = controller
        isHidden = true
        backgroundColor = .black
        tintColor = .white
        alignment = .center
        spacing = 8
        isLayoutMarginsRelativeArrangement = true
        directionalLayoutMargins = .init(top: 0, leading: 8, bottom: 0, trailing: 8)
        semanticContentAttribute = .forceLeftToRight
        for label in [position, length] {
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            label.textColor = .white
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        for button in [play, sound, controls] {
            button.widthAnchor.constraint(equalToConstant: 32).isActive = true
            button.heightAnchor.constraint(equalToConstant: 36).isActive = true
        }
        play.accessibilityIdentifier = "VideoPlayPause"
        play.addAction(UIAction { _ in toggle() }, for: .touchUpInside)
        sound.addAction(UIAction { [weak self] _ in
            self?.controller?.player?.isMuted.toggle()
            self?.refresh()
        }, for: .touchUpInside)
        controls.addAction(UIAction { [weak self] _ in
            guard let self, let controller = self.controller else { return }
            self.useSystemControls(!controller.showsPlaybackControls)
        }, for: .touchUpInside)
        timeline.semanticContentAttribute = .forceLeftToRight
        timeline.accessibilityIdentifier = "VideoTimeline"
        timeline.accessibilityLabel = german ? "Wiedergabeposition" : "Playback position"
        timeline.minimumTrackTintColor = .systemBlue
        timeline.maximumTrackTintColor = .darkGray
        timeline.addTarget(self, action: #selector(seek), for: .valueChanged)
        [play, position, timeline, length, sound, controls].forEach(addArrangedSubview)
    }
    required init(coder: NSCoder) { fatalError() }

    private func useSystemControls(_ system: Bool) {
        controller?.showsPlaybackControls = system
        for item in [play, position, timeline, length, sound] { item.isHidden = system }
        controls.setImage(UIImage(systemName: system ? "slider.horizontal.3" : "ellipsis.circle"), for: .normal)
        controls.accessibilityLabel = system ? (german ? "Zeitleiste" : "Timeline")
            : (german ? "Systemsteuerung für Video" : "System video controls")
    }

    func attach(_ player: AVPlayer) {
        guard observation?.player !== player else { return }
        detach()
        guard let seconds = player.currentItem?.duration.seconds, seconds.isFinite, seconds > 0 else { return }
        useSystemControls(false)
        isHidden = false
        let token = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 5), queue: .main) {
            [weak self, weak player] _ in
            guard let self, let player, self.observation?.player === player else { return }
            self.refresh()
        }
        observation = (player, token)
        refresh()
    }

    func detach() {
        if let observation { observation.player.removeTimeObserver(observation.token) }
        observation = nil
        timeline.value = 0
        position.text = "00:00"
        timeline.accessibilityValue = position.text
        seekID = nil
        isHidden = true
    }
    deinit {
        if let observation { observation.player.removeTimeObserver(observation.token) }
    }

    private func refresh() {
        guard let player = observation?.player, let duration = player.currentItem?.duration.seconds,
              duration.isFinite, duration > 0 else { return }
        let paused = player.timeControlStatus == .paused
        play.setImage(UIImage(systemName: paused ? "play.fill" : "pause.fill"), for: .normal)
        play.accessibilityLabel = paused ? (german ? "Abspielen" : "Play") : "Pause"
        sound.setImage(UIImage(systemName: player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"), for: .normal)
        sound.accessibilityLabel = player.isMuted ? (german ? "Ton an" : "Unmute") : (german ? "Ton aus" : "Mute")
        length.text = MediaPlaybackPolicy.timeLabel(duration)
        let now = player.currentTime().seconds
        // Catalyst's native slider tracking flag can remain set after a
        // custom track click. Only an outstanding seek owns the position.
        guard seekID == nil, now.isFinite else { return }
        timeline.value = Float(now / duration)
        position.text = MediaPlaybackPolicy.timeLabel(now)
        timeline.accessibilityValue = position.text
    }

    @objc private func seek() {
        guard let player = observation?.player, let item = player.currentItem,
              let seconds = MediaPlaybackPolicy.seekTime(fraction: Double(timeline.value), duration: item.duration.seconds) else { return }
        position.text = MediaPlaybackPolicy.timeLabel(seconds)
        timeline.accessibilityValue = position.text
        let id = UUID()
        seekID = id
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.seekID == id else { return }
                self.seekID = nil
                self.refresh()
            }
        }
    }
}
#endif
