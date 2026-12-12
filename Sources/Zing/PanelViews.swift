import AppKit

/// The floating panel. Created with `.nonactivatingPanel` so it can become
/// key and take typing while the app the user was in stays frontmost; that
/// is what lets ⌘V land in the right place the moment the panel closes.
final class ZingPanel: NSPanel {
    /// Returns true when the key equivalent was handled.
    var keyEquivalentHandler: ((NSEvent) -> Bool)?

    init(size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        hidesOnDeactivate = false
    }

    // Without this a borderless panel never becomes key.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if keyEquivalentHandler?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// The search field. Edits can be vetoed (while a copy is in flight).
final class SearchField: NSTextField, NSTextViewDelegate {
    var allowsEdits: () -> Bool = { true }

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange,
                           replacementString: String?) -> Bool {
        allowsEdits()
    }
}

/// Rounded vibrancy backdrop.
final class PanelBackgroundView: NSVisualEffectView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .popover
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = Theme.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.gray.withAlphaComponent(0.35).cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// A hairline that follows the appearance.
final class SeparatorView: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.separatorColor.cgColor
    }
}

/// Grey tiles in the grid's shape, shown while the first results load, so
/// the panel never flashes empty.
final class SkeletonView: NSView {
    override var isFlipped: Bool { true }

    private static let aspects: [Double] = [1.33, 1.0, 1.78, 0.8, 1.5, 1.33, 1.0, 1.25, 1.78, 1.0, 1.33, 0.75,
                                            1.6, 1.0, 1.33, 1.78, 1.2, 0.9, 1.33, 1.5]

    override func draw(_ dirtyRect: NSRect) {
        let geometry = JustifiedLayout.compute(
            sections: [GridSectionSpec(title: nil, aspects: Self.aspects, maxRows: 4)], width: bounds.width)
        let color = isDarkAppearance ? NSColor.white.withAlphaComponent(0.11) : NSColor.black.withAlphaComponent(0.11)
        color.setFill()
        for frame in geometry.itemFrames.first ?? [] where frame.minY < bounds.maxY {
            NSBezierPath(roundedRect: frame, xRadius: Theme.cellCornerRadius, yRadius: Theme.cellCornerRadius).fill()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// Centered symbol + title + detail (+ optional button) for the states where
/// there is no grid to show: no results, offline, Tenor changed.
final class MessageView: NSView {
    private let icon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let button = NSButton(title: "Try again", target: nil, action: nil)
    var onAction: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        icon.imageScaling = .scaleNone
        icon.contentTintColor = .tertiaryLabelColor
        titleLabel.font = Theme.font(17, .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.alignment = .center
        detailLabel.font = .systemFont(ofSize: 13)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.alignment = .center
        detailLabel.maximumNumberOfLines = 3
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.target = self
        button.action = #selector(act)
        for view in [icon, titleLabel, detailLabel, button] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(symbol: String, title: String, detail: String, actionTitle: String?) {
        let config = NSImage.SymbolConfiguration(pointSize: 34, weight: .regular)
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        titleLabel.stringValue = title
        detailLabel.stringValue = detail
        button.isHidden = actionTitle == nil
        if let actionTitle { button.title = actionTitle }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = min(bounds.width - 80, 420)
        let detailSize = detailLabel.sizeThatFits(NSSize(width: width, height: 200))
        let buttonHeight: CGFloat = button.isHidden ? 0 : 32 + 14
        let total = 46 + 12 + 22 + 6 + detailSize.height + buttonHeight
        var y = bounds.midY + total / 2 + 10 // nudge above center
        y -= 46
        icon.frame = NSRect(x: bounds.midX - 30, y: y, width: 60, height: 46)
        y -= 12 + 22
        titleLabel.frame = NSRect(x: bounds.midX - width / 2, y: y, width: width, height: 22)
        y -= 6 + detailSize.height
        detailLabel.frame = NSRect(x: bounds.midX - width / 2, y: y, width: width, height: detailSize.height)
        if !button.isHidden {
            button.sizeToFit()
            y -= 14 + button.frame.height
            button.frame.origin = NSPoint(x: bounds.midX - button.frame.width / 2, y: y)
        }
    }

    @objc private func act() { onAction?() }
}

/// A short confirmation that appears inside the panel ("Saved to Desktop")
/// and fades on its own.
final class ToastView: NSView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 15
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = Theme.ink.withAlphaComponent(0.94).cgColor
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor
        label.font = Theme.font(13, .semibold)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingMiddle
        icon.contentTintColor = Theme.bolt
        addSubview(icon)
        addSubview(label)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// - Parameter duration: nil keeps the toast up until `dismiss()`.
    func show(symbol: String, text: String, isError: Bool = false, duration: TimeInterval? = 1.6) {
        hideWork?.cancel()
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .bold)
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        icon.contentTintColor = isError ? NSColor.systemOrange : Theme.bolt
        label.stringValue = text
        layoutIn(superview)
        isHidden = false
        alphaValue = 1
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        guard let duration else { return }
        let work = DispatchWorkItem { [weak self] in self?.dismiss() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func dismiss(animated: Bool = true) {
        hideWork?.cancel()
        guard !isHidden else { return }
        guard animated else { isHidden = true; return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.alphaValue == 0 else { return }
            self.isHidden = true
        })
    }

    private func layoutIn(_ container: NSView?) {
        guard let container else { return }
        label.sizeToFit()
        let maxLabel = container.bounds.width - 120
        let labelWidth = min(label.frame.width, maxLabel)
        let width = 14 + 18 + 6 + labelWidth + 16
        frame = NSRect(x: (container.bounds.width - width) / 2, y: Theme.footerHeight + 14, width: width, height: 30)
        icon.frame = NSRect(x: 12, y: 6, width: 18, height: 18)
        label.frame = NSRect(x: 12 + 18 + 6, y: (30 - label.frame.height) / 2, width: labelWidth,
                             height: label.frame.height)
    }
}

/// A keycap and what it does: [↩] Copy.
final class KeyHintView: NSView {
    private let key = NSTextField(labelWithString: "")
    private let action = NSTextField(labelWithString: "")
    private let cap = NSView()

    init(key keyText: String, action actionText: String) {
        super.init(frame: .zero)
        cap.wantsLayer = true
        cap.layer?.cornerRadius = 4.5
        cap.layer?.cornerCurve = .continuous
        addSubview(cap)
        key.stringValue = keyText
        key.font = .systemFont(ofSize: 11, weight: .semibold)
        key.alignment = .center
        action.stringValue = actionText
        action.font = Theme.font(12, .medium)
        addSubview(key)
        addSubview(action)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        arrange()
        refreshColors()
    }

    /// Hints for actions that cannot happen right now are dimmed.
    var isDimmed = false { didSet { if oldValue != isDimmed { alphaValue = isDimmed ? 0.35 : 1 } } }

    func setAction(_ text: String) {
        guard action.stringValue != text else { return }
        action.stringValue = text
        arrange()
    }

    private func arrange() {
        key.sizeToFit()
        action.sizeToFit()
        let capWidth = max(key.frame.width + 9, 20)
        cap.frame = NSRect(x: 0, y: 0, width: capWidth, height: 18)
        key.frame = NSRect(x: 0, y: (18 - key.frame.height) / 2, width: capWidth, height: key.frame.height)
        action.frame.origin = NSPoint(x: capWidth + 5, y: (18 - action.frame.height) / 2)
        frame.size = NSSize(width: action.frame.maxX, height: 18)
        setAccessibilityLabel("\(key.stringValue) \(action.stringValue)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    private func refreshColors() {
        let dark = isDarkAppearance
        // Explicit colours rather than vibrancy-dependent ones: these hold up
        // over any backdrop the panel happens to float above.
        cap.layer?.backgroundColor = (dark ? NSColor.white.withAlphaComponent(0.16)
                                           : NSColor.black.withAlphaComponent(0.09)).cgColor
        key.textColor = dark ? NSColor.white.withAlphaComponent(0.92) : NSColor.black.withAlphaComponent(0.8)
        action.textColor = dark ? NSColor.white.withAlphaComponent(0.72) : NSColor.black.withAlphaComponent(0.66)
    }
}
