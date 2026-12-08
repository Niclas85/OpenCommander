import UIKit

final class CompactActionToolbar: UIView {
    private let buttons: [UIButton]
    private var savedOperationStates: [ObjectIdentifier: Bool]?
    func setOperationRestriction(active: Bool, allowed: UIButton?) {
        if active {
            if savedOperationStates == nil { savedOperationStates = Dictionary(uniqueKeysWithValues: buttons.map { (ObjectIdentifier($0), $0.isEnabled) }) }
            for button in buttons { button.isEnabled = button === allowed }
        } else if let saved = savedOperationStates {
            for button in buttons { button.isEnabled = saved[ObjectIdentifier(button)] ?? false }
            savedOperationStates = nil
        }
    }
#if targetEnvironment(macCatalyst)
    private let gap: CGFloat = 6
#else
    private let gap: CGFloat = 2
#endif
    private let horizontalPadding: CGFloat = 6

    init(buttons: [UIButton]) {
        self.buttons = buttons
        super.init(frame: .zero)
        for button in buttons {
            button.translatesAutoresizingMaskIntoConstraints = true
            button.constraints.filter { $0.firstAttribute == .height }.forEach { $0.isActive = false }
            button.titleLabel?.numberOfLines = 1
            button.contentEdgeInsets = UIEdgeInsets(top: 4, left: 3, bottom: 4, right: 3)
            addSubview(button)
        }
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: CGSize {
#if targetEnvironment(macCatalyst)
        CGSize(width: UIView.noIntrinsicMetric, height: 36)
#else
        CGSize(width: UIView.noIntrinsicMetric, height: 28)
#endif
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        let buttons = self.buttons.filter { !$0.isHidden }
        guard !buttons.isEmpty else { return }
        func widths(fontSize: CGFloat) -> [CGFloat] {
            let font = UIFont.systemFont(ofSize: fontSize)
            return buttons.map {
                max(24, ceil((($0.currentTitle ?? "") as NSString).size(withAttributes: [.font: font]).width)
                    + horizontalPadding + ($0.currentImage == nil ? 0 : 20))
            }
        }
        let spacing = CGFloat(max(0, buttons.count - 1)) * gap
        // Keep every complete localized label in one row, including Move.
        // Use one shared font size so longer translations remain consistent.
#if targetEnvironment(macCatalyst)
        var fontSize: CGFloat = 13
#else
        var fontSize: CGFloat = 10
#endif
        var sizes = widths(fontSize: fontSize)
        while sizes.reduce(0, +) + spacing > bounds.width && fontSize > 1 {
            fontSize -= 0.1
            sizes = widths(fontSize: fontSize)
        }
        var extra = max(0, bounds.width - sizes.reduce(0, +) - spacing) / CGFloat(buttons.count)
#if targetEnvironment(macCatalyst)
        extra = min(extra, 24)
#endif
        var x: CGFloat = 0
        for (index, button) in buttons.enumerated() {
            button.titleLabel?.font = .systemFont(ofSize: fontSize)
            button.frame = CGRect(x: x, y: 0, width: sizes[index] + extra, height: bounds.height)
            x += sizes[index] + extra + gap
        }
    }
}
