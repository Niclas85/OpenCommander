import UIKit
import QuickLookThumbnailing

/// Only visible History cards ask for a local thumbnail. Metadata is checked
/// on a bounded background queue, never while rebuilding fifty card views.
final class CommanderHistoryThumbnail: UIImageView {
    private static let metadataQueue: OperationQueue = {
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility; return queue
    }()
    private let candidates: [URL]
    private var generation = UUID()
    private var metadataWork: BlockOperation?
    private var request: QLThumbnailGenerator.Request?
    private var finished = false
    private var started = false
    init(candidates: [URL], index: Int) {
        self.candidates = candidates
        super.init(frame: .zero)
        contentMode = .scaleAspectFit
        image = UIImage(systemName: "photo")
        tintColor = .secondaryLabel
        isAccessibilityElement = true
        accessibilityLabel = L10n.get("preview")
        accessibilityIdentifier = "HistoryPreview-\(index)"
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 76), heightAnchor.constraint(equalToConstant: 54)])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func cancel() {
        generation = UUID(); metadataWork?.cancel(); metadataWork = nil
        if let request { QLThumbnailGenerator.shared.cancel(request) }
        request = nil; started = false
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancel() }
    }
    func updateVisibility(in scroll: UIScrollView) {
        var ancestor: UIView? = self
        while let view = ancestor {
            if view.isHidden || view.alpha <= 0.01 { cancel(); return }
            ancestor = view.superview
        }
        guard window != nil,
              convert(bounds, to: scroll).intersects(scroll.bounds) else { cancel(); return }
        guard !started, !finished else { return }
        started = true
        let token = generation, candidates = candidates
        let work = BlockOperation()
        work.addExecutionBlock { [weak self, weak work] in
            var eligible: [URL] = []
            for url in candidates {
                guard work?.isCancelled == false else { return }
                if HistoryThumbnailInput.isMaterializedRegularFile(url) { eligible.append(url) }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                self.metadataWork = nil
                self.load(eligible, token: token)
            }
        }
        metadataWork = work; Self.metadataQueue.addOperation(work)
    }
    private func load(_ urls: [URL], token: UUID) {
        guard generation == token else { return }
        guard let url = urls.first else { finished = true; return }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 76, height: 54), scale: 1, representationTypes: .thumbnail)
        self.request = request
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            DispatchQueue.main.async {
                guard let self, self.generation == token else { return }
                self.request = nil
                if let representation {
                    self.image = representation.uiImage; self.finished = true
                    self.accessibilityValue = url.lastPathComponent
                } else { self.load(Array(urls.dropFirst()), token: token) }
            }
        }
    }
}
final class CommanderHistoryScrollView: UIScrollView {
    var previews: [CommanderHistoryThumbnail] = []
    override func layoutSubviews() {
        super.layoutSubviews()
        for preview in previews { preview.updateVisibility(in: self) }
    }
    func cancelPreviews() { previews.forEach { $0.cancel() } }
}
