#if targetEnvironment(macCatalyst)
import UIKit
import UniformTypeIdentifiers

@MainActor
final class DrawingComparisonController: UIViewController, UIScrollViewDelegate, UIDocumentPickerDelegate {
    private static var german: Bool { L10n.currentLanguage.hasPrefix("de") }
    static var titleText: String { german ? "Zeichnungen und Dokumente vergleichen" : "Compare drawings and documents" }
    private func t(_ de: String, _ en: String) -> String { Self.german ? de : en }
    private var urls: [URL?] = [nil,nil]
    private var picking = 0
    private var reportFile: URL?
    private var worker: Task<DrawingComparison.Result,Error>?
    private var result: DrawingComparison.Result?
    private var region = -1
    private var page = 1
    private var generation = 0
    private let scroll = UIScrollView()
    private let canvas = UIView()
    private let image = UIImageView(), second = UIImageView()
    private let cut = UIView(), marker = UIView()
    private let slider = UISlider()
    private let modes = UISegmentedControl()
    private let sensitivity = UISegmentedControl()
    private let align = UISwitch()
    private let status = UILabel(), pages = UILabel(), position = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let files = [UIButton(type: .system),UIButton(type: .system)]
    private var previous, nextPage, report, previousRegion, nextRegion: UIButton!
    private var lastSize = CGSize.zero

    init(left: [URL], right: [URL], activeLeft: Bool) {
        super.init(nibName: nil, bundle: nil)
        let active = activeLeft ? left : right
        if active.count == 2 { urls = [active[0],active[1]] }
        else { urls = [left.count == 1 ? left[0] : nil,right.count == 1 ? right[0] : nil] }
        modalPresentationStyle = .formSheet
        preferredContentSize = CGSize(width: 1150,height: 800)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit {
        worker?.cancel()
        if let reportFile { try? FileManager.default.removeItem(at: reportFile) }
    }

    private func button(_ title: String, icon: String, _ action: @escaping (DrawingComparisonController) -> Void) -> UIButton {
        let b = UIButton(type: .system)
        var config = UIButton.Configuration.tinted()
        config.title = title
        config.image = UIImage(systemName: icon)
        config.imagePadding = 5
        config.buttonSize = .small
        b.configuration = config
        b.accessibilityLabel = title
        b.addAction(UIAction { [weak self] _ in if let self { action(self) } }, for: .touchUpInside)
        return b
    }
    private func row(_ views: UIView...) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.spacing = 8
        stack.alignment = .center
        return stack
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let title = UILabel()
        title.font = .preferredFont(forTextStyle: .title2)
        title.text = Self.titleText
        report = button(t("Seite als PDF","Page as PDF"), icon: "square.and.arrow.up") { $0.exportPage() }
        let close = button(t("Schliessen","Close"), icon: "xmark") { $0.dismiss(animated: true) }
        let header = row(title, UIView(), report, close)
        for (i, file) in files.enumerated() {
            file.accessibilityIdentifier = "DrawingFile-\(i)"
            file.titleLabel?.lineBreakMode = .byTruncatingMiddle
            file.backgroundColor = .secondarySystemBackground
            file.layer.cornerRadius = 9
            file.heightAnchor.constraint(equalToConstant: 42).isActive = true
            file.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            file.addAction(UIAction { [weak self] _ in self?.choose(i) }, for: .touchUpInside)
        }
        let swap = button(t("Tauschen","Swap"), icon: "arrow.left.arrow.right") {
            $0.urls.swapAt(0,1); $0.load()
        }
        let inputs = row(files[0],swap,files[1])
        files[0].widthAnchor.constraint(equalTo: files[1].widthAnchor).isActive = true
        let titles = [t("Differenz","Changes"),t("Schieber","Wipe"),t("Nebeneinander","Side by side"),t("Alt","Old"),t("Neu","New")]
        for (i,label) in titles.enumerated() { modes.insertSegment(withTitle: label, at: i, animated: false) }
        modes.selectedSegmentIndex = 0
        modes.addTarget(self,action: #selector(display),for: .valueChanged)
        for (i,label) in [t("Fein","Fine"),"Normal",t("Grob","Coarse")].enumerated() {
            sensitivity.insertSegment(withTitle: label, at: i, animated: false)
        }
        sensitivity.selectedSegmentIndex = 1
        sensitivity.accessibilityLabel = t("Empfindlichkeit","Sensitivity")
        sensitivity.addTarget(self,action: #selector(load),for: .valueChanged)
        let alignText = UILabel()
        alignText.text = t("Versatz ausgleichen","Align translation")
        align.accessibilityLabel = alignText.text
        align.addTarget(self,action: #selector(load),for: .valueChanged)
        let options = row(modes,UIView(),sensitivity,alignText,align)
        previous = button(t("Zurück","Previous"),icon: "chevron.left") { $0.page -= 1; $0.load() }
        nextPage = button(t("Weiter","Next"),icon: "chevron.right") { $0.page += 1; $0.load() }
        previousRegion = button("",icon:"arrow.up") { $0.focus(-1) }
        nextRegion = button("",icon:"arrow.down") { $0.focus(1) }
        previousRegion.accessibilityLabel = t("Vorherige Änderung","Previous change")
        nextRegion.accessibilityLabel = t("Nächste Änderung","Next change")
        let smaller = button("",icon:"minus.magnifyingglass") { $0.zoom(0.7) }
        let larger = button("",icon:"plus.magnifyingglass") { $0.zoom(1.5) }
        smaller.accessibilityLabel = t("Verkleinern","Zoom out")
        larger.accessibilityLabel = t("Vergrössern","Zoom in")
        let fit = button(t("Einpassen","Fit"),icon:"arrow.up.left.and.arrow.down.right") { $0.fit() }
        let navigation = row(previous,pages,nextPage,UIView(),previousRegion,position,nextRegion,UIView(),smaller,fit,larger)
        scroll.backgroundColor = .secondarySystemBackground
        scroll.layer.cornerRadius = 10
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.delegate = self
        scroll.addSubview(canvas)
        for item in [image,second,cut,marker] { canvas.addSubview(item) }
        cut.backgroundColor = .systemBlue
        marker.layer.borderColor = UIColor.systemOrange.cgColor
        marker.backgroundColor = UIColor.systemOrange.withAlphaComponent(0.1)
        slider.value = 0.5
        slider.accessibilityLabel = t("Trennlinie","Divider")
        slider.addTarget(self, action: #selector(divide), for: .valueChanged)
        status.numberOfLines = 3
        status.font = .preferredFont(forTextStyle: .subheadline)
        status.accessibilityIdentifier = "DrawingStatus"
        let stack = UIStackView(arrangedSubviews: [header,inputs,options,scroll,slider,navigation,row(spinner,status)])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([stack.topAnchor.constraint(equalTo: guide.topAnchor,constant: 18),
            stack.bottomAnchor.constraint(equalTo: guide.bottomAnchor,constant: -18),
            stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor,constant: 18),
            stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor,constant: -18)])
        load()
    }

    private func choose(_ index: Int) {
        picking = index
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf,.image,.svg, UTType(filenameExtension: "dxf") ?? .data], asCopy: false)
        picker.delegate = self
        picker.directoryURL = urls[index]?.deletingLastPathComponent()
        picker.allowsMultipleSelection = true
        present(picker, animated: true)
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { clearReport() }
    private func clearReport() {
        if let reportFile { try? FileManager.default.removeItem(at: reportFile) }
        reportFile = nil
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt picked: [URL]) {
        if reportFile != nil { clearReport(); return }
        guard !picked.isEmpty, picked.count <= 2 else {
            status.text = t("Bitte höchstens zwei Dateien wählen.","Select at most two files."); return
        }
        if picked.count == 2 { urls = [picked[0],picked[1]] }
        else { urls[picking] = picked[0] }
        page = 1
        load()
    }

    @objc private func load() {
        generation += 1
        let token = generation
        worker?.cancel()
        result = nil
        spinner.stopAnimating()
        for i in 0...1 {
            let name = urls[i]?.lastPathComponent ?? t("PDF, DXF, SVG oder Bild auswählen…","Choose PDF, DXF, SVG or image…")
            files[i].setTitle((i == 0 ? t("Alt","Old") : t("Neu","New")) + "   ·   " + name, for: .normal)
        }
        display()
        guard let a = urls[0], let b = urls[1] else {
            status.text = t("Wähle zwei Dateien oder markiere sie vor dem Öffnen in der Dateiliste.","Choose two files here or select them in the file list before opening this tool.")
            return
        }
        status.text = t("Seite wird verglichen …","Comparing page …")
        spinner.startAnimating()
        let tolerance = [0,24,72][sensitivity.selectedSegmentIndex]
        let registration = align.isOn, number = page
        let work = Task.detached(priority: .userInitiated) {
            let first = a.startAccessingSecurityScopedResource(), second = b.startAccessingSecurityScopedResource()
            defer {
                if first { a.stopAccessingSecurityScopedResource() }
                if second { b.stopAccessingSecurityScopedResource() }
            }
            return try DrawingComparison.compare(a,b,page: number,tolerance: tolerance,align: registration)
        }
        worker = work
        Task { [weak self] in
            let outcome = await work.result
            guard let self, token == self.generation else { return }
            self.spinner.stopAnimating()
            switch outcome {
            case .success(let value):
                self.result = value
                self.display()
            case .failure(let error):
                self.status.text = (error as? DrawingComparison.Failure) == .locked
                    ? self.t("Das PDF ist gesperrt.","The PDF is locked.")
                    : self.t("Vergleich nicht möglich. Dateien prüfen oder Versatzausgleich ausschalten.","Comparison failed. Check the files or disable alignment.")
                if (error as? DrawingComparison.Failure) == .dxf {
                    self.status.text = self.t("DXF nicht lesbar oder Geometrie nicht unterstützt. Bitte als 2D-ASCII-DXF oder PDF exportieren.","Unsupported DXF geometry or invalid file. Export as 2D ASCII DXF or PDF.")
                } else if (error as? DrawingComparison.Failure) == .svg {
                    self.status.text = self.t("Bitte ein statisches SVG ohne externe Inhalte oder ein PNG verwenden.","Use a static, self-contained SVG or a PNG.")
                }
                self.previous.isEnabled = number > 1
            }
        }
    }

    private var mode: Int { modes.selectedSegmentIndex }
    private func description(_ value: DrawingComparison.Result) -> String {
        var parts = [value.changed == 0 ? t("Keine sichtbaren Pixelunterschiede","No visible pixel differences") :
            "\(value.changed) " + t("abweichende Pixel","different pixels")]
        if page > value.pages[0] { parts.append(t("Seite hinzugefügt","Page added")) }
        else if page > value.pages[1] { parts.append(t("Seite entfernt","Page removed")) }
        else if value.sizes[0] != value.sizes[1] {
            parts.append(value.sizes.map { "\(Int($0.width)) × \(Int($0.height))" }.joined(separator: " → "))
        }
        if value.offset != .zero { parts.append("Δ x \(Int(value.offset.x)), y \(Int(value.offset.y)) px") }
        if let move = value.moves.first {
            parts.append("\(value.moves.count) " + t("verschoben (blau)","moved (blue)") +
                         (value.moves.count == 1 ? "  Δ x \(move.dx), y \(move.dy) px" : ""))
        }
        return parts.joined(separator: "   ·   ")
    }
    private var legend: String {
        t("Rot: entfernt / heller   ·   Grün: hinzugefügt / dunkler   ·   Violett: Farbwechsel",
          "Red: removed / lighter   ·   Green: added / darker   ·   Purple: colour change")
    }
    @objc private func display() {
        region = -1
        marker.isHidden = true
        report.isEnabled = result != nil
        previous.isEnabled = page > 1
        nextPage.isEnabled = page < (result?.pages.max() ?? 1)
        pages.text = result.map { "\(page) / \($0.pages.max() ?? 1)" } ?? "—"
        position.text = "\(result?.regions.count ?? 0) " + t("Bereiche","regions")
        previousRegion.isEnabled = !(result?.regions.isEmpty ?? true)
        nextRegion.isEnabled = previousRegion.isEnabled
        slider.isHidden = result == nil || mode != 1
        canvas.isHidden = result == nil
        guard let result else { image.image = nil; second.image = nil; return }
        status.text = description(result) + (mode == 0 ? "\n" + legend : "")
        scroll.minimumZoomScale = 0.001
        scroll.zoomScale = 1
        let size = CGSize(width: result.overlay.width, height: result.overlay.height)
        canvas.frame = CGRect(x: 0,y: 0,width: size.width * (mode == 2 ? 2 : 1),height: size.height)
        image.frame = CGRect(origin: .zero,size: size)
        image.image = UIImage(cgImage: mode == 0 ? result.overlay : mode == 4 ? result.revision : result.original)
        second.image = UIImage(cgImage: result.revision)
        second.layer.mask = nil
        second.frame = image.frame.offsetBy(dx: mode == 2 ? size.width : 0,dy: 0)
        second.isHidden = mode != 1 && mode != 2
        cut.isHidden = mode != 1
        divide()
        // The slider and legend change the stack height when switching modes.
        // Fit only after the scroll view has its new viewport.
        view.setNeedsLayout()
        view.layoutIfNeeded()
        fit()
    }
    @objc private func divide() {
        guard mode == 1 else { return }
        let x = second.bounds.width * CGFloat(slider.value)
        let mask = CALayer()
        mask.backgroundColor = UIColor.black.cgColor
        mask.frame = CGRect(x: x,y: 0,width: second.bounds.width-x,height: second.bounds.height)
        second.layer.mask = mask
        cut.frame = CGRect(x: x,y: 0,width: 3,height: second.bounds.height)
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if lastSize != scroll.bounds.size { lastSize = scroll.bounds.size; fit() }
    }
    private func fit() {
        guard result != nil, scroll.bounds.width > 0, scroll.bounds.height > 0 else { return }
        let scale = min(scroll.bounds.width / canvas.bounds.width,scroll.bounds.height / canvas.bounds.height) * 0.98
        scroll.maximumZoomScale = max(4,scale * 8)
        scroll.minimumZoomScale = scale
        scroll.zoomScale = scale
        scrollViewDidZoom(scroll)
        scroll.contentOffset = CGPoint(x: -scroll.contentInset.left, y: -scroll.contentInset.top)
    }
    private func zoom(_ multiplier: CGFloat) {
        guard result != nil else { return }
        scroll.setZoomScale(min(scroll.maximumZoomScale,max(scroll.minimumZoomScale,scroll.zoomScale * multiplier)),animated: true)
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { canvas }
    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        let dx = max(0,(scroll.bounds.width-canvas.frame.width)/2)
        let dy = max(0,(scroll.bounds.height-canvas.frame.height)/2)
        scroll.contentSize = canvas.frame.size
        scroll.contentInset = UIEdgeInsets(top: dy,left: dx,bottom: dy,right: dx)
        marker.layer.borderWidth = 2 / max(0.001,scroll.zoomScale)
    }
    private func focus(_ direction: Int) {
        guard let result, !result.regions.isEmpty else { return }
        if mode != 0 { modes.selectedSegmentIndex = 0; display() }
        let count = result.regions.count
        region = ((region < 0 && direction < 0 ? 0 : region) + direction + count) % count
        position.text = "\(region+1) / \(count)"
        marker.frame = result.regions[region]
        marker.isHidden = false
        scroll.zoom(to: marker.frame.insetBy(dx: -100,dy: -100).intersection(canvas.bounds),animated: true)
    }
    private func exportPage() {
        guard let result, let a = urls[0], let b = urls[1] else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("OpenCommander-\(UUID().uuidString).pdf")
        let bounds = CGRect(x: 0,y: 0,width: 842,height: 595)
        do {
            try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: url) { context in
                context.beginPage()
                let labels = [Self.titleText + "   ·   " + (pages.text ?? ""),
                              a.lastPathComponent + " → " + b.lastPathComponent,
                              description(result),legend]
                for (i,text) in labels.enumerated() {
                    (text as NSString).draw(in: CGRect(x: 24,y: 16+i*21,width: 794,height: 20),
                        withAttributes: [.font: UIFont.systemFont(ofSize: i == 0 ? 15 : 11),.foregroundColor: UIColor.black])
                }
                let w = CGFloat(result.overlay.width), h = CGFloat(result.overlay.height)
                let scale = min(794/w,460/h)
                UIImage(cgImage: result.overlay).draw(in: CGRect(x: (842-w*scale)/2,y: 108,width: w*scale,height: h*scale))
            }
            reportFile = url
            let picker = UIDocumentPickerViewController(forExporting: [url],asCopy: true)
            picker.delegate = self
            present(picker,animated: true)
        } catch {
            try? FileManager.default.removeItem(at: url)
            status.text = t("PDF konnte nicht erstellt werden.","Could not create PDF.")
        }
    }
}
#endif
