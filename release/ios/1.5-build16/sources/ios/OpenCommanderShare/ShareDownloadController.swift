import UIKit
import QuickLook
import UniformTypeIdentifiers

private final class ShareDownloadRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map(SharedDownloads.permitsDownload) == true ? request : nil)
    }
}

final class ShareDownloadController: UIViewController, QLPreviewControllerDataSource {
    private let titleLabel = UILabel()
    private let detail = UILabel()
    private let progress = UIActivityIndicatorView(style: .medium)
    private let save = UIButton(type: .system)
    private let close = UIButton(type: .system)
    private let preview = UIButton(type: .system)
    private var task: Task<Void, Never>?
    private var files: [URL] = []
    private var providers: [NSItemProvider] = []
    private var confirmedLink: URL?
    private let network = URLSession(configuration: .ephemeral, delegate: ShareDownloadRedirects(), delegateQueue: nil)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        titleLabel.text = localized("download")
        titleLabel.font = .preferredFont(forTextStyle: .title2)
        titleLabel.accessibilityTraits = .header
        detail.text = localized("confirm")
        detail.font = .preferredFont(forTextStyle: .body)
        for label in [titleLabel, detail] {
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
        }
        save.setTitle(localized("save"), for: .normal)
        save.accessibilityIdentifier = "ShareDownloadSave"
        save.addTarget(self, action: #selector(saveTapped), for: .touchUpInside)
        close.setTitle(localized("cancel"), for: .normal)
        close.accessibilityIdentifier = "ShareDownloadClose"
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        preview.setTitle(localized("preview"), for: .normal)
        preview.accessibilityIdentifier = "ShareDownloadPreview"
        preview.addTarget(self, action: #selector(showPreview), for: .touchUpInside)
        preview.isHidden = true
        progress.hidesWhenStopped = true

        let stack = UIStackView(arrangedSubviews: [titleLabel, detail, progress, save, preview, close])
        stack.axis = .vertical
        stack.spacing = 14
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safe.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48),
            save.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            preview.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            close.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
        providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        if providers.isEmpty || providers.count > SharedDownloads.maximumItems { showFailure() }
    }

    private func localized(_ key: String) -> String {
        NSLocalizedString(key, comment: "")
    }

    @objc private func saveTapped() {
        guard task == nil else { return }
        let link = confirmedLink
        save.isHidden = true
        detail.text = localized("working")
        progress.startAnimating()
        task = Task { [weak self] in
            guard let self else { return }
            defer { self.task = nil; self.progress.stopAnimating() }
            do {
                if link == nil, providers.count == 1, let provider = providers.first,
                   provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
                   fileType(for: provider) == nil {
                    let url = try await sharedURL(from: provider)
                    try Task.checkCancellation()
                    guard SharedDownloads.permitsDownload(url) else { throw SharedDownloads.Failure.invalidLink }
                    confirmedLink = url
                    detail.text = String(format: localized("link"), url.host ?? "")
                    save.isHidden = false
                    return
                }
                let stage = try SharedDownloads.createStage(in: SharedDownloads.inbox())
                defer { try? FileManager.default.removeItem(at: stage) }
                var saved: [URL] = []
                var partial = false
                if let link {
                    saved.append(try await download(link, into: stage))
                } else {
                    for provider in providers {
                        try Task.checkCancellation()
                        do { saved.append(try await copy(provider, into: stage)) }
                        catch { partial = true }
                    }
                }
                try Task.checkCancellation()
                guard !saved.isEmpty else { throw SharedDownloads.Failure.invalidFile }
                let batch = try SharedDownloads.publish(stage)
                files = saved.map { batch.appendingPathComponent($0.lastPathComponent) }
                detail.text = localized(partial ? "partial" : "done")
                preview.isHidden = !files.contains { QLPreviewController.canPreview($0 as NSURL) }
                close.setTitle(localized("close"), for: .normal)
                showPreview()
            } catch {
                if !Task.isCancelled { showFailure() }
            }
        }
    }

    @objc private func closeTapped() {
        task?.cancel()
        network.invalidateAndCancel()
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    private func showFailure() {
        detail.text = localized("failed")
        save.isHidden = true
        close.setTitle(localized("close"), for: .normal)
    }

    @objc private func showPreview() {
        guard !preview.isHidden, presentedViewController == nil, view.window != nil else { return }
        let controller = QLPreviewController()
        controller.dataSource = self
        present(controller, animated: true)
    }

    private var previewableFiles: [URL] { files.filter { QLPreviewController.canPreview($0 as NSURL) } }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { previewableFiles.count }
    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        previewableFiles[index] as NSURL
    }

    private func fileType(for provider: NSItemProvider) -> UTType? {
        provider.registeredTypeIdentifiers.compactMap { UTType($0) }.first {
            $0.conforms(to: .data) && !$0.conforms(to: .url)
                && !$0.conforms(to: .folder)
                && !($0.conforms(to: .text) && provider.hasItemConformingToTypeIdentifier(UTType.url.identifier))
        }
    }

    private func sharedURL(from provider: NSItemProvider, type: UTType = .url) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, error in
                if let url = item as? URL { continuation.resume(returning: url) }
                else { continuation.resume(throwing: error ?? SharedDownloads.Failure.invalidFile) }
            }
        }
    }

    private func copy(_ provider: NSItemProvider, into stage: URL) async throws -> URL {
        if provider.hasItemConformingToTypeIdentifier(UTType.folder.identifier) {
            throw SharedDownloads.Failure.invalidFile
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           let source = try? await sharedURL(from: provider, type: .fileURL), source.isFileURL {
            let copied = await Task.detached(priority: .userInitiated) {
                let scoped = source.startAccessingSecurityScopedResource()
                defer { if scoped { source.stopAccessingSecurityScopedResource() } }
                let coordinator = NSFileCoordinator()
                var coordinationError: NSError?
                var saved: URL?
                coordinator.coordinate(readingItemAt: source, options: [], error: &coordinationError) { available in
                    saved = try? SharedDownloads.copyFile(available, named: source.lastPathComponent, to: stage)
                }
                return coordinationError == nil ? saved : nil
            }.value
            if let copied { return copied }
            // Some providers vend a file URL without a usable scope, but can
            // still supply a representation owned by the extension.
        }
        guard let type = fileType(for: provider) else { throw SharedDownloads.Failure.invalidFile }
        let suggestedName = provider.suggestedName
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                guard let url else {
                    continuation.resume(throwing: error ?? SharedDownloads.Failure.invalidFile)
                    return
                }
                let fallback = suggestedName ?? url.lastPathComponent
                let ext = url.pathExtension.isEmpty ? (type.preferredFilenameExtension ?? "") : url.pathExtension
                let name = (fallback as NSString).pathExtension.isEmpty && !ext.isEmpty ? "\(fallback).\(ext)" : fallback
                continuation.resume(with: Result { try SharedDownloads.copyFile(url, named: name, to: stage) })
            }
        }
    }

    private func download(_ link: URL, into stage: URL) async throws -> URL {
        var request = URLRequest(url: link, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
        let (file, response) = try await network.download(for: request)
        defer { try? FileManager.default.removeItem(at: file) }
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              let final = response.url, SharedDownloads.permitsDownload(final),
              !["text/html", "application/xhtml+xml"].contains(response.mimeType?.lowercased() ?? "") else {
            throw SharedDownloads.Failure.invalidLink
        }
        let name = response.suggestedFilename ?? final.lastPathComponent
        return try await Task.detached(priority: .userInitiated) {
            try SharedDownloads.copyFile(file, named: name, to: stage)
        }.value
    }
}
