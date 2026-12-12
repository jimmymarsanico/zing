import AppKit

/// One titled group of GIFs in the grid.
struct GridSection {
    enum Kind { case favorites, recents, trending, results }
    var kind: Kind
    var title: String?
    var items: [GIFItem]
    var maxRows: Int?
    /// More pages may still arrive for this section.
    var hasMore = false
    /// Shorter rows (Favorites, Recents).
    var isCompact = false

    static let compactRowHeight: CGFloat = 92
}

/// Lays items out from a precomputed `GridGeometry`.
final class GridLayout: NSCollectionViewLayout {
    var geometry = GridGeometry()

    override var collectionViewContentSize: NSSize {
        NSSize(width: collectionView?.bounds.width ?? Theme.panelWidth, height: geometry.contentHeight)
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        var result: [NSCollectionViewLayoutAttributes] = []
        for row in geometry.rows(intersecting: rect) {
            for item in row.items {
                if let attributes = layoutAttributesForItem(at: IndexPath(item: item, section: row.section)) {
                    result.append(attributes)
                }
            }
        }
        for (section, frame) in geometry.headerFrames.enumerated() {
            if let frame, frame.intersects(rect),
               let attributes = layoutAttributesForSupplementaryView(
                   ofKind: NSCollectionView.elementKindSectionHeader,
                   at: IndexPath(item: 0, section: section)) {
                result.append(attributes)
            }
        }
        return result
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard let frame = geometry.frame(at: GridPosition(section: indexPath.section, item: indexPath.item)) else {
            return nil
        }
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: indexPath)
        attributes.frame = frame
        return attributes
    }

    override func layoutAttributesForSupplementaryView(
        ofKind elementKind: NSCollectionView.SupplementaryElementKind, at indexPath: IndexPath
    ) -> NSCollectionViewLayoutAttributes? {
        guard geometry.headerFrames.indices.contains(indexPath.section),
              let frame = geometry.headerFrames[indexPath.section] else { return nil }
        let attributes = NSCollectionViewLayoutAttributes(forSupplementaryViewOfKind: elementKind, with: indexPath)
        attributes.frame = frame
        return attributes
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool { false }
}

/// The collection view never takes keyboard focus: the search field keeps
/// it, and the panel routes arrows here explicitly.
private final class GridCollectionView: NSCollectionView {
    override var acceptsFirstResponder: Bool { false }
}

protocol GridControllerDelegate: AnyObject {
    func gridDidActivate(_ item: GIFItem)
    func gridDidToggleFavorite(_ item: GIFItem)
    func gridDidSave(_ item: GIFItem)
    func gridMenu(for item: GIFItem) -> NSMenu?
    func gridSelectionDidChange()
    func gridDidNearEnd()
}

/// Owns the grid: layout, cell reuse, selection, and the preview players.
///
/// Memory stays bounded because only cells on screen (plus a small reuse
/// margin) exist, each player streams frames instead of holding them, and
/// players for GIFs that scrolled away are paused and eventually dropped.
final class GridController: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate, GIFCellDelegate {
    weak var delegate: GridControllerDelegate?

    let scrollView = NSScrollView()
    private let collectionView = GridCollectionView()
    private let layout = GridLayout()
    private let media: MediaStore
    private let library: Library

    private(set) var sections: [GridSection] = []
    private(set) var geometry = GridGeometry()
    private(set) var selection: GridPosition?
    /// Column the user is travelling down with ↑/↓, kept across rows.
    private var preferredX: CGFloat?

    private var players: [String: PreviewPlayer] = [:]
    private var previewLoads: [String: Task<Void, Never>] = [:]
    private var sharpLoads: [String: Task<Void, Never>] = [:]
    private var sharpenWork: DispatchWorkItem?
    /// Download progress to draw on a cell, keyed by item id.
    private var progressByID: [String: Double] = [:]
    var forcesHoverOnSelection = false

    /// Sharp previews are skipped above this size: not worth the bytes.
    private static let sharpPreviewByteLimit = 1_500_000
    private static let playerLimit = 60

    init(media: MediaStore, library: Library) {
        self.media = media
        self.library = library
        super.init()

        collectionView.collectionViewLayout = layout
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.isSelectable = false
        collectionView.backgroundColors = [.clear]
        collectionView.register(GIFCellItem.self, forItemWithIdentifier: GIFCellItem.identifier)
        collectionView.register(SectionHeaderView.self,
                                forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                                withIdentifier: SectionHeaderView.identifier)

        scrollView.documentView = collectionView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(didScroll),
                                               name: NSView.boundsDidChangeNotification,
                                               object: scrollView.contentView)
    }

    // MARK: Content

    var isEmpty: Bool { geometry.isEmpty }

    var selectedItem: GIFItem? {
        guard let selection, geometry.contains(selection) else { return nil }
        return sections[selection.section].items[selection.item]
    }

    /// Replaces the grid's content.
    /// - Parameter resetSelection: true for a new result set (select the first
    ///   item, scroll to top); false to keep the selection (appended page,
    ///   favorites/recents changed).
    func setSections(_ newSections: [GridSection], resetSelection: Bool) {
        let previousID = selectedItem?.id
        let previousSection = selection.map { sections.indices.contains($0.section) ? sections[$0.section].kind : nil } ?? nil

        sections = newSections.filter { !$0.items.isEmpty }
        // The full width, not contentSize: a legacy (always-visible) scroller
        // would otherwise make the right margin wider than the left.
        let width = scrollView.bounds.width > 0 ? scrollView.bounds.width : Theme.panelWidth
        geometry = JustifiedLayout.compute(
            sections: sections.map {
                GridSectionSpec(title: $0.title, aspects: $0.items.map(\.aspectRatio),
                                maxRows: $0.maxRows, hidesIncompleteLastRow: $0.hasMore,
                                rowHeight: $0.isCompact ? GridSection.compactRowHeight : nil)
            },
            width: width)
        layout.geometry = geometry
        collectionView.reloadData()
        collectionView.setFrameSize(NSSize(width: width, height: max(geometry.contentHeight, 1)))

        if resetSelection {
            preferredX = nil
            selection = geometry.first
            scrollView.contentView.scroll(to: .zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        } else if let previousID {
            // Find the same GIF again, preferring the section it was in.
            var found: GridPosition?
            for (sectionIndex, section) in sections.enumerated() {
                guard let index = section.items.firstIndex(where: { $0.id == previousID }),
                      geometry.contains(GridPosition(section: sectionIndex, item: index)) else { continue }
                let position = GridPosition(section: sectionIndex, item: index)
                if found == nil || section.kind == previousSection { found = position }
            }
            selection = found ?? geometry.first
        } else {
            selection = geometry.first
        }
        collectionView.layoutSubtreeIfNeeded()
        // Whatever Return would copy must be on screen.
        if !resetSelection { scrollToSelection() }
        refreshVisibleCells()
        evictPlayers()
        scheduleSharpen()
        delegate?.gridSelectionDidChange()
    }

    /// Re-reads favorite state and selection for cells on screen.
    func refreshVisibleCells() {
        for case let cellItem as GIFCellItem in collectionView.visibleItems() {
            guard let indexPath = collectionView.indexPath(for: cellItem), let item = cellItem.cell.item else { continue }
            let position = GridPosition(section: indexPath.section, item: indexPath.item)
            let selected = position == selection
            cellItem.cell.isSelectedCell = selected
            cellItem.cell.isFavorite = library.isFavorite(item.id)
            cellItem.cell.progress = progressByID[item.id]
            cellItem.cell.forcesHover = forcesHoverOnSelection && selected
            // While a copy is downloading, everything but that GIF steps back.
            cellItem.cell.isDeemphasized = !progressByID.isEmpty && progressByID[item.id] == nil
        }
    }

    func setProgress(_ fraction: Double?, for id: String) {
        progressByID[id] = fraction
        refreshVisibleCells()
    }

    func clearProgress() {
        guard !progressByID.isEmpty else { return }
        progressByID.removeAll()
        refreshVisibleCells()
    }

    func setDimmed(_ dimmed: Bool) {
        let alpha: CGFloat = dimmed ? 0.4 : 1
        if scrollView.alphaValue != alpha { scrollView.alphaValue = alpha }
    }

    // MARK: Selection

    enum Direction { case left, right, up, down, pageUp, pageDown, first, last }

    func moveSelection(_ direction: Direction) {
        guard let current = selection, geometry.contains(current) else {
            select(geometry.first)
            return
        }
        var target: GridPosition?
        switch direction {
        case .left:
            target = geometry.horizontalNeighbor(of: current, forward: false)
            preferredX = nil
        case .right:
            target = geometry.horizontalNeighbor(of: current, forward: true)
            preferredX = nil
        case .up, .down, .pageUp, .pageDown:
            let x = preferredX ?? geometry.frame(at: current)?.midX ?? 0
            preferredX = x
            let step: Int
            switch direction {
            case .up: step = -1
            case .down: step = 1
            case .pageUp: step = -3
            default: step = 3
            }
            // Page moves clamp to the first/last row instead of doing nothing.
            var delta = step
            while delta != 0, target == nil {
                target = geometry.verticalNeighbor(of: current, rowDelta: delta, preferredX: x)
                delta += delta > 0 ? -1 : 1
            }
        case .first:
            target = geometry.first
            preferredX = nil
        case .last:
            target = geometry.last
            preferredX = nil
        }
        if let target, target != current { select(target) }
    }

    func select(_ position: GridPosition?) {
        guard let position, geometry.contains(position) else { return }
        selection = position
        refreshVisibleCells()
        scrollToSelection()
        scheduleSharpen()
        delegate?.gridSelectionDidChange()
        checkNearEnd()
    }

    private func scrollToSelection() {
        guard let selection, var frame = geometry.frame(at: selection) else { return }
        // Bring the section header along when landing on a section's first row.
        if let header = geometry.headerFrames[selection.section],
           let row = geometry.rowIndex(of: selection), geometry.rows[row].items.lowerBound == 0 {
            frame = frame.union(header)
        }
        let padded = frame.insetBy(dx: 0, dy: -10)
        let visible = scrollView.contentView.bounds
        var origin = visible.origin
        if padded.minY < visible.minY {
            origin.y = padded.minY
        } else if padded.maxY > visible.maxY {
            origin.y = padded.maxY - visible.height
        } else {
            return
        }
        origin.y = max(0, min(origin.y, max(geometry.contentHeight - visible.height, 0)))
        scrollView.contentView.scroll(to: origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    @objc private func didScroll() {
        scheduleSharpen()
        checkNearEnd()
    }

    private func checkNearEnd() {
        let visible = scrollView.contentView.bounds
        var near = visible.maxY > geometry.contentHeight - visible.height * 1.5
        if let selection, let row = geometry.rowIndex(of: selection), row >= geometry.rows.count - 4 { near = true }
        if near, !geometry.isEmpty { delegate?.gridDidNearEnd() }
    }

    // MARK: Players

    /// True once every cell on screen is showing a frame (used by snapshots
    /// and timings).
    var visiblePreviewsReady: Bool {
        let cells = collectionView.visibleItems().compactMap { ($0 as? GIFCellItem)?.cell }
        return !cells.isEmpty && cells.allSatisfy(\.hasFrame)
    }

    var visibleSharpPreviewsReady: Bool {
        let cells = collectionView.visibleItems().compactMap { ($0 as? GIFCellItem)?.cell }
        return !cells.isEmpty && cells.allSatisfy { cell in
            guard let item = cell.item, let player = cell.player else { return false }
            return player.loadedQuality >= 2 || !wantsSharpPreview(item, cellHeight: cell.bounds.height)
        }
    }

    var visibleCellCount: Int { collectionView.visibleItems().count }

    var onFirstPreviewFrame: (() -> Void)?

    /// A player drives one layer, and the same GIF can be on screen twice
    /// (in Recents and in Trending, say), so players are per section + GIF.
    private static func playerKey(_ item: GIFItem, in kind: GridSection.Kind) -> String {
        "\(kind)/\(item.id)"
    }

    private func player(for item: GIFItem, in kind: GridSection.Kind) -> PreviewPlayer {
        let key = Self.playerKey(item, in: kind)
        if let existing = players[key] { return existing }
        let player = PreviewPlayer(id: key)
        player.onFirstFrame = { [weak self] in self?.onFirstPreviewFrame?() }
        players[key] = player
        return player
    }

    private func startPreviewLoad(for item: GIFItem, player: PreviewPlayer) {
        let key = player.id
        guard player.loadedQuality == 0, previewLoads[key] == nil else { return }
        let media = self.media
        previewLoads[key] = Task(priority: .userInitiated) { @MainActor [weak self] in
            // The fetch (memory cache, disk cache, then network) and the
            // decode both happen off the main thread.
            if let data = try? await media.previewData(for: item.preview, itemID: item.id) {
                await Task.detached(priority: .userInitiated) { player.load(data, quality: 1) }.value
            }
            // A cancelled task may have been replaced; leave the newer one be.
            if !Task.isCancelled { self?.previewLoads[key] = nil }
        }
    }

    private func wantsSharpPreview(_ item: GIFItem, cellHeight: CGFloat) -> Bool {
        guard let sharp = item.sharpPreview, sharp.url != item.preview.url else { return false }
        let scale = scrollView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        // Only when the small preview is being stretched and the sharp one
        // is actually bigger and not enormous.
        return CGFloat(item.preview.height) < cellHeight * scale * 0.9
            && sharp.height > item.preview.height
            && sharp.size <= Self.sharpPreviewByteLimit
    }

    /// Once scrolling and selection have been still for a moment, replace the
    /// small previews on screen with sharp ones. Doing it only after things
    /// settle keeps typing and arrowing cheap.
    private func scheduleSharpen() {
        sharpenWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.sharpenVisible() }
        sharpenWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func sharpenVisible() {
        guard scrollView.window?.isVisible == true || forcesSharpening else { return }
        evictPlayers()
        for case let cellItem as GIFCellItem in collectionView.visibleItems() {
            let cell = cellItem.cell
            guard let item = cell.item, let player = cell.player, let sharp = item.sharpPreview,
                  player.loadedQuality == 1, sharpLoads[player.id] == nil,
                  wantsSharpPreview(item, cellHeight: cell.bounds.height) else { continue }
            let media = self.media
            let key = player.id
            sharpLoads[key] = Task(priority: .utility) { @MainActor [weak self] in
                if let data = try? await media.previewData(for: sharp, itemID: item.id) {
                    await Task.detached(priority: .utility) { player.load(data, quality: 2) }.value
                }
                if !Task.isCancelled { self?.sharpLoads[key] = nil }
            }
        }
    }

    /// Snapshots render a never-shown window, so `window.isVisible` is false.
    var forcesSharpening = false

    /// Players for GIFs no longer on screen are kept for a while (scrolling
    /// back is instant) and dropped oldest-first beyond a limit.
    private func evictPlayers() {
        guard players.count > Self.playerLimit else { return }
        let attached = Set(collectionView.visibleItems().compactMap { ($0 as? GIFCellItem)?.cell.player?.id })
        let candidates = players.values
            .filter { !attached.contains($0.id) }
            .sorted { $0.lastUsed < $1.lastUsed }
        for player in candidates.prefix(players.count - Self.playerLimit / 2) {
            players[player.id] = nil
            previewLoads[player.id]?.cancel()
            previewLoads[player.id] = nil
            sharpLoads[player.id]?.cancel()
            sharpLoads[player.id] = nil
        }
    }

    /// Panel hidden for a while: free decode state, keep the visible frames.
    func unloadPlayers() {
        for task in previewLoads.values { task.cancel() }
        for task in sharpLoads.values { task.cancel() }
        previewLoads.removeAll()
        sharpLoads.removeAll()
        let attached = Set(collectionView.visibleItems().compactMap { ($0 as? GIFCellItem)?.cell.player?.id })
        for (key, player) in players {
            if attached.contains(key) { player.unload() } else { players[key] = nil }
        }
    }

    /// After `unloadPlayers()`: start the visible previews moving again.
    func reloadVisiblePreviews() {
        for case let cellItem as GIFCellItem in collectionView.visibleItems() {
            if let item = cellItem.cell.item, let player = cellItem.cell.player {
                startPreviewLoad(for: item, player: player)
            }
        }
        scheduleSharpen()
    }

    // MARK: NSCollectionViewDataSource

    func numberOfSections(in collectionView: NSCollectionView) -> Int { sections.count }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        geometry.displayedCount(in: section)
    }

    func collectionView(_ collectionView: NSCollectionView,
                        itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let cellItem = collectionView.makeItem(withIdentifier: GIFCellItem.identifier, for: indexPath)
        guard let gifCell = cellItem as? GIFCellItem,
              sections.indices.contains(indexPath.section),
              sections[indexPath.section].items.indices.contains(indexPath.item) else { return cellItem }
        let item = sections[indexPath.section].items[indexPath.item]
        let position = GridPosition(section: indexPath.section, item: indexPath.item)
        let kind = sections[indexPath.section].kind
        let player = player(for: item, in: kind)
        gifCell.cell.delegate = self
        // Under a "Favorites" heading a star on every tile is just clutter.
        gifCell.cell.showsFavoriteBadgeAtRest = kind != .favorites
        if let frame = geometry.frame(at: position) { gifCell.cell.setFrameSize(frame.size) }
        gifCell.cell.configure(item: item, player: player,
                               isFavorite: library.isFavorite(item.id),
                               isSelected: position == selection)
        gifCell.cell.progress = progressByID[item.id]
        gifCell.cell.forcesHover = forcesHoverOnSelection && position == selection
        startPreviewLoad(for: item, player: player)
        return cellItem
    }

    func collectionView(_ collectionView: NSCollectionView,
                        viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                        at indexPath: IndexPath) -> NSView {
        let view = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: SectionHeaderView.identifier,
                                                        for: indexPath)
        if let header = view as? SectionHeaderView, sections.indices.contains(indexPath.section) {
            header.label.stringValue = sections[indexPath.section].title ?? ""
            header.needsLayout = true
        }
        return view
    }

    // MARK: NSCollectionViewDelegate

    func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem,
                        forRepresentedObjectAt indexPath: IndexPath) {
        guard let gifCell = item as? GIFCellItem else { return }
        // A preview that scrolled away before it loaded is not worth finishing.
        if let player = gifCell.cell.player, player.loadedQuality == 0 {
            previewLoads[player.id]?.cancel()
            previewLoads[player.id] = nil
        }
        gifCell.cell.releasePlayer()
    }

    // MARK: GIFCellDelegate

    private func position(of cell: GIFCellView) -> GridPosition? {
        for case let cellItem as GIFCellItem in collectionView.visibleItems() where cellItem.view === cell {
            guard let indexPath = collectionView.indexPath(for: cellItem) else { return nil }
            return GridPosition(section: indexPath.section, item: indexPath.item)
        }
        return nil
    }

    private func selectQuietly(_ cell: GIFCellView) {
        guard let position = position(of: cell), geometry.contains(position), position != selection else { return }
        selection = position
        preferredX = nil
        refreshVisibleCells()
        delegate?.gridSelectionDidChange()
    }

    func cellDidClick(_ cell: GIFCellView, item: GIFItem) {
        selectQuietly(cell)
        delegate?.gridDidActivate(item)
    }

    func cellDidToggleFavorite(_ item: GIFItem) { delegate?.gridDidToggleFavorite(item) }
    func cellDidSave(_ item: GIFItem) { delegate?.gridDidSave(item) }
    func cellMenu(for cell: GIFCellView, item: GIFItem) -> NSMenu? {
        selectQuietly(cell)
        return delegate?.gridMenu(for: item)
    }
}
