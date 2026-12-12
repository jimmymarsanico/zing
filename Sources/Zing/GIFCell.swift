import AppKit

protocol GIFCellDelegate: AnyObject {
    func cellDidClick(_ cell: GIFCellView, item: GIFItem)
    func cellDidToggleFavorite(_ item: GIFItem)
    func cellDidSave(_ item: GIFItem)
    func cellMenu(for cell: GIFCellView, item: GIFItem) -> NSMenu?
}

/// A small round button shown over a GIF on hover (favorite, save).
final class CellButton: NSButton {
    var symbolName = "star" { didSet { refresh() } }
    var tint: NSColor = .white { didSet { refresh() } }

    init(symbolName: String, toolTip: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: 26, height: 26))
        self.symbolName = symbolName
        self.toolTip = toolTip
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        setAccessibilityLabel(toolTip)
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func refresh() {
        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .bold)
        image = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip)?
            .withSymbolConfiguration(config)
        contentTintColor = tint
    }
}

/// One GIF in the grid: the animated preview, the selection ring, hover
/// buttons, and the download progress bar.
final class GIFCellView: NSView {
    weak var delegate: GIFCellDelegate?
    private(set) var item: GIFItem?
    private(set) var player: PreviewPlayer?

    private let imageView = NSView()
    private let keyline = NSView()
    private let ring = NSView()
    private let favoriteButton = CellButton(symbolName: "star", toolTip: "Favorite (⌘D)")
    private let saveButton = CellButton(symbolName: "arrow.down.to.line", toolTip: "Save to Desktop (⌘S)")
    private let progressTrack = NSView()
    private let progressFill = NSView()
    private var trackingArea: NSTrackingArea?
    private var pressed = false

    var isSelectedCell = false { didSet { if oldValue != isSelectedCell { refreshChrome() } } }
    var isFavorite = false { didSet { if oldValue != isFavorite { refreshChrome() } } }
    /// Snapshots force the hover buttons on, since nothing can hover offscreen.
    var forcesHover = false { didSet { refreshChrome() } }
    private var isHovering = false { didSet { if oldValue != isHovering { refreshChrome() } } }
    var showsFavoriteBadgeAtRest = true { didSet { if oldValue != showsFavoriteBadgeAtRest { refreshChrome() } } }
    var isDeemphasized = false { didSet { if oldValue != isDeemphasized { alphaValue = isDeemphasized ? 0.35 : 1 } } }
    /// nil hides the bar; 0…1 shows download progress.
    var progress: Double? { didSet { refreshProgress() } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        for view in [keyline, ring, imageView, progressTrack, favoriteButton, saveButton] {
            view.wantsLayer = true
            addSubview(view)
        }
        imageView.layer?.cornerRadius = Theme.cellCornerRadius
        imageView.layer?.cornerCurve = .continuous
        imageView.layer?.masksToBounds = true
        imageView.layer?.contentsGravity = .resizeAspectFill
        imageView.layer?.minificationFilter = .trilinear
        imageView.layer?.magnificationFilter = .linear

        keyline.layer?.borderWidth = 5
        keyline.layer?.cornerRadius = Theme.cellCornerRadius + 5
        keyline.layer?.cornerCurve = .continuous
        ring.layer?.borderWidth = 3.5
        ring.layer?.cornerRadius = Theme.cellCornerRadius + 3.5
        ring.layer?.cornerCurve = .continuous

        progressTrack.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        progressTrack.layer?.cornerRadius = 4
        progressTrack.layer?.masksToBounds = true
        progressFill.wantsLayer = true
        progressFill.layer?.backgroundColor = Theme.bolt.cgColor
        progressTrack.addSubview(progressFill)

        favoriteButton.target = self
        favoriteButton.action = #selector(toggleFavorite)
        saveButton.target = self
        saveButton.action = #selector(save)

        refreshChrome()
        refreshProgress()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Configuration

    func configure(item: GIFItem, player: PreviewPlayer, isFavorite: Bool, isSelected: Bool) {
        releasePlayer()
        self.item = item
        self.player = player
        self.isFavorite = isFavorite
        isSelectedCell = isSelected
        progress = nil
        toolTip = item.displayTitle
        setAccessibilityLabel(item.displayTitle)
        if let layer = imageView.layer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.contents = nil
            layer.backgroundColor = Theme.placeholder(for: item.id, dark: isDarkAppearance).cgColor
            CATransaction.commit()
            let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            player.attach(to: layer, pixelHeight: bounds.height * scale)
        }
        refreshChrome()
    }

    /// True once the tile itself is showing a frame.
    var hasFrame: Bool { imageView.layer?.contents != nil }

    func releasePlayer() {
        if let layer = imageView.layer { player?.detach(from: layer) }
        player = nil
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageView.frame = bounds
        keyline.frame = bounds.insetBy(dx: -5, dy: -5)
        ring.frame = bounds.insetBy(dx: -3.5, dy: -3.5)
        progressTrack.frame = NSRect(x: 7, y: 7, width: max(bounds.width - 14, 0), height: 8)
        CATransaction.commit()
        refreshProgress()
        refreshChrome()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if let item, imageView.layer?.contents == nil {
            imageView.layer?.backgroundColor = Theme.placeholder(for: item.id, dark: isDarkAppearance).cgColor
        }
        refreshChrome()
    }

    private func refreshChrome() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        keyline.isHidden = !isSelectedCell
        ring.isHidden = !isSelectedCell
        keyline.layer?.borderColor = Theme.ink.withAlphaComponent(0.9).cgColor
        ring.layer?.borderColor = Theme.bolt.cgColor

        let hovering = isHovering || forcesHover
        let narrow = bounds.width < 76
        favoriteButton.symbolName = isFavorite ? "star.fill" : "star"
        favoriteButton.tint = isFavorite ? Theme.bolt : .white
        favoriteButton.toolTip = isFavorite ? "Remove from Favorites (⌘D)" : "Favorite (⌘D)"
        // A favorite keeps its star visible so the state is readable at rest.
        favoriteButton.isHidden = !(hovering || (isFavorite && showsFavoriteBadgeAtRest))
        saveButton.isHidden = !hovering || narrow
        // Top-right corner (the view is not flipped: maxY is the top edge).
        // The star sits in the corner unless the save button is there.
        let corner = NSPoint(x: bounds.maxX - 26 - 6, y: bounds.maxY - 26 - 6)
        saveButton.frame.origin = corner
        favoriteButton.frame.origin = saveButton.isHidden ? corner : NSPoint(x: corner.x - 26 - 5, y: corner.y)
        CATransaction.commit()
    }

    private func refreshProgress() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        progressTrack.isHidden = progress == nil
        let fraction = CGFloat(min(max(progress ?? 0, 0.04), 1))
        progressFill.frame = NSRect(x: 0, y: 0, width: progressTrack.bounds.width * fraction,
                                    height: progressTrack.bounds.height)
        CATransaction.commit()
    }

    // MARK: Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    func resetHover() { isHovering = false }

    // A click anywhere on the GIF that is not on a hover button means "copy".
    // The buttons are subviews, so their clicks never reach these methods.
    override func mouseDown(with event: NSEvent) { pressed = true }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = false }
        guard pressed, let item, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        delegate?.cellDidClick(self, item: item)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let item else { return nil }
        return delegate?.cellMenu(for: self, item: item)
    }

    @objc private func toggleFavorite() {
        if let item { delegate?.cellDidToggleFavorite(item) }
    }

    @objc private func save() {
        if let item { delegate?.cellDidSave(item) }
    }
}

final class GIFCellItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("GIFCellItem")

    var cell: GIFCellView { view as! GIFCellView }

    override func loadView() { view = GIFCellView() }

    override func prepareForReuse() {
        super.prepareForReuse()
        cell.releasePlayer()
        cell.resetHover()
        cell.progress = nil
        cell.isDeemphasized = false
    }
}

/// "Favorites", "Recently copied", "Trending now".
final class SectionHeaderView: NSView, NSCollectionViewElement {
    static let identifier = NSUserInterfaceItemIdentifier("SectionHeaderView")

    let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = Theme.font(12.5, .semibold)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        label.sizeToFit()
        label.frame = NSRect(x: 2, y: 5, width: min(label.frame.width, bounds.width - 4), height: label.frame.height)
    }
}
