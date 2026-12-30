import Cocoa
import GradeLinkCore

/// Everything drawn over the picture in a window. Neutral grays only, so nothing colored sits next to a grade.
/// With a picture it stays invisible until the pointer is over the window.
@MainActor
final class WindowChrome: NSView {
    /// Picks GradeLink in Resolve. Set on one Mac only.
    var onPick: (() -> Void)? { didSet { update() } }
    var onResume: (() -> Void)?
    var onHover: ((Bool) -> Void)?

    private let icon = NSImageView()
    private let heading = NSTextField(labelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let action = PillButton()
    private let empty = NSStackView()
    private let pill = PillButton()
    private var status: FeedStatus?
    private var hasPicture = false
    private var note: String?
    private var isHovered = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        icon.symbolConfiguration = .init(pointSize: 30, weight: .light)
        icon.contentTintColor = NSColor(white: 0.45, alpha: 1)
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        heading.textColor = NSColor(white: 0.9, alpha: 1)
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = NSColor(white: 0.58, alpha: 1)
        for label in [heading, detail] {
            label.alignment = .center
            label.isSelectable = false
        }
        heading.lineBreakMode = .byWordWrapping
        heading.maximumNumberOfLines = 2
        for button in [action, pill] {
            button.target = self
            button.action = #selector(press)
        }
        empty.orientation = .vertical
        empty.spacing = 6
        for view in [icon, heading, detail, action] { empty.addArrangedSubview(view) }
        empty.setCustomSpacing(14, after: icon)
        empty.setCustomSpacing(18, after: detail)
        for view in [empty, pill] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        for label in [heading, detail] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        NSLayoutConstraint.activate([
            empty.centerXAnchor.constraint(equalTo: centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: centerYAnchor),
            empty.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -32),
            detail.widthAnchor.constraint(lessThanOrEqualToConstant: 280),
            pill.centerXAnchor.constraint(equalTo: centerXAnchor),
            pill.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            pill.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -24),
        ])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        pill.alphaValue = 0
        update()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func setStatus(_ new: FeedStatus, hasPicture: Bool) {
        status = new
        self.hasPicture = hasPicture
        if new == .live { note = nil }
        update()
    }

    /// What the button is doing, or why it failed.
    func setNote(_ text: String?) {
        note = text
        update()
    }

    private func update() {
        guard let status else {
            empty.isHidden = true
            return
        }
        let label = onPick == nil ? nil : status.action
        empty.isHidden = hasPicture || status == .live
        icon.image = NSImage(systemSymbolName: status.symbol, accessibilityDescription: nil)
        heading.stringValue = status.heading
        detail.stringValue = note ?? status.hint
        action.isHidden = label == nil
        if let label { action.set(label) }
        if let note { pill.set(note.components(separatedBy: "\n")[0]) } else if let label { pill.set(label) }
        pill.isHidden = !hasPicture || label == nil
        fade()
    }

    private func fade() {
        NSAnimationContext.runAnimationGroup {
            $0.duration = 0.18
            pill.animator().alphaValue = isHovered || note != nil ? 1 : 0
        }
    }

    override func mouseEntered(with _: NSEvent) { hover(true) }
    override func mouseExited(with _: NSEvent) { hover(false) }

    func hover(_ on: Bool) {
        isHovered = on
        fade()
        onHover?(on)
    }

    @objc private func press() {
        if status == .background { onResume?() } else { onPick?() }
    }

    override var mouseDownCanMoveWindow: Bool { true }
}

/// Dark capsule with light text. Works on the first click, also while another app is in front.
@MainActor
final class PillButton: NSButton {
    init() {
        super.init(frame: .zero)
        isBordered = false
        lineBreakMode = .byTruncatingTail
        wantsLayer = true
        layer?.backgroundColor = CGColor(gray: 0.16, alpha: 0.88)
        layer?.borderColor = CGColor(gray: 1, alpha: 0.14)
        layer?.borderWidth = 1
        layer?.cornerCurve = .continuous
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func set(_ text: String) {
        attributedTitle = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor(white: 0.95, alpha: 1)])
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: super.intrinsicContentSize.width + 28, height: 30)
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    override var isHighlighted: Bool { didSet { layer?.backgroundColor = CGColor(gray: isHighlighted ? 0.32 : 0.16, alpha: 0.88) } }
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
}
