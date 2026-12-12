import AppKit
import QuartzCore

/// The search panel: window, search field, grid, footer, and every action.
///
/// Keyboard model: the search field always has focus, so typing always goes
/// to the query. Arrow keys, Return and Esc arrive as text-system commands
/// (`doCommandBy`), where they are redirected to the grid instead of the
/// caret. ⌘S / ⌘D are caught as key equivalents by the panel.
final class PanelController: NSObject, NSTextFieldDelegate, NSWindowDelegate, GridControllerDelegate {
    let panel: ZingPanel
    let model: SearchModel
    let grid: GridController
    private let media: MediaStore
    private let library: Library
    /// Where copies go. The developer tools inject a private pasteboard.
    var pasteboard: NSPasteboard = .general
    var saveDirectory: URL = AppEnvironment.current.saveDirectory
    var onOpenSettings: (() -> Void)?
    /// Called after a copy lands on the pasteboard (timing tools).
    var onCopied: ((GIFItem, URL) -> Void)?
    /// HUD confirmations are suppressed by the developer tools.
    var showsHUD = true

    private let background = PanelBackgroundView()
    private let searchIcon = NSImageView()
    private let field = SearchField()
    private let spinner = NSProgressIndicator()
    private let topSeparator = SeparatorView()
    private let bottomSeparator = SeparatorView()
    private let skeleton = SkeletonView()
    private let message = MessageView()
    private let toast = ToastView()
    private let footer = NSView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let attribution = NSTextField(labelWithString: "")
    private let gearButton = NSButton()
    private var hints: [KeyHintView] = []

    private var displayedKey = ""
    private var prefetch: GIFDownload?
    private var prefetchWork: DispatchWorkItem?
    private var pendingCopy: (item: GIFItem, download: GIFDownload, token: UUID, start: CFTimeInterval)?
    /// Return was pressed while this query's results were still loading;
    /// copy its first result when they arrive.
    private var queuedReturnQuery: String?
    private var queuedReturnTimeout: DispatchWorkItem?
    private var isRenderSuspended = false
    private var needsRender = false
    private var unloadWork: DispatchWorkItem?
    private var playersUnloaded = false
    private var currentMessageHasAction = false
    private var hiddenAt = Date.distantPast
    var lastHidden: Date { hiddenAt }
    private var clearOnNextShow = false
    private var globalClickMonitor: Any?
    /// Developer tools pin a state for snapshots.
    enum Override { case skeleton, downloading(Double) }
    var override: Override? { didSet { render() } }

    var isVisible: Bool { panel.isVisible }

    init(provider: GIFProvider, media: MediaStore = .shared, library: Library = .shared) {
        self.media = media
        self.library = library
        model = SearchModel(provider: provider)
        grid = GridController(media: media, library: library)
        panel = ZingPanel(size: NSSize(width: Theme.panelWidth, height: Theme.panelHeight))
        super.init()
        buildViews()
        panel.delegate = self
        panel.keyEquivalentHandler = { [weak self] event in self?.handleKeyEquivalent(event) ?? false }
        grid.delegate = self
        grid.onFirstPreviewFrame = { Timings.shared.previewDisplayed() }
        model.onChange = { [weak self] in self?.render() }
        library.onChange = { [weak self] in self?.libraryChanged() }
        AnimationClock.shared.setPaused(true)
        render()
    }

    // MARK: View construction

    private func buildViews() {
        let size = NSSize(width: Theme.panelWidth, height: Theme.panelHeight)
        background.frame = NSRect(origin: .zero, size: size)
        background.autoresizingMask = [.width, .height]
        panel.contentView = background

        let barY = size.height - Theme.searchBarHeight
        let iconConfig = NSImage.SymbolConfiguration(pointSize: 19, weight: .medium)
        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(iconConfig)
        searchIcon.contentTintColor = .secondaryLabelColor
        searchIcon.frame = NSRect(x: 18, y: barY + (Theme.searchBarHeight - 26) / 2, width: 26, height: 26)
        background.addSubview(searchIcon)

        field.font = Theme.font(22, .medium)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.textColor = .labelColor
        field.placeholderAttributedString = NSAttributedString(
            string: "Search GIFs",
            attributes: [.font: Theme.font(22, .regular), .foregroundColor: NSColor.secondaryLabelColor])
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.cell?.usesSingleLineMode = true
        field.delegate = self
        // While a copy is waiting on its download, typing must not cancel it
        // (a reflexive ⌘V would otherwise paste into the field and do that).
        field.allowsEdits = { [weak self] in self?.pendingCopy == nil }
        field.setAccessibilityLabel("Search GIFs")
        let fieldHeight: CGFloat = 30
        field.frame = NSRect(x: 52, y: barY + (Theme.searchBarHeight - fieldHeight) / 2 - 1,
                             width: size.width - 52 - 48, height: fieldHeight)
        background.addSubview(field)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.frame = NSRect(x: size.width - 38, y: barY + (Theme.searchBarHeight - 16) / 2, width: 16, height: 16)
        background.addSubview(spinner)

        topSeparator.wantsLayer = true
        topSeparator.frame = NSRect(x: 0, y: barY - 1, width: size.width, height: 1)
        background.addSubview(topSeparator)

        let contentFrame = NSRect(x: 0, y: Theme.footerHeight, width: size.width,
                                  height: barY - 1 - Theme.footerHeight)
        grid.scrollView.frame = contentFrame
        background.addSubview(grid.scrollView)
        skeleton.frame = contentFrame
        background.addSubview(skeleton)
        message.frame = contentFrame
        message.onAction = { [weak self] in self?.model.retry() }
        background.addSubview(message)

        bottomSeparator.wantsLayer = true
        bottomSeparator.frame = NSRect(x: 0, y: Theme.footerHeight, width: size.width, height: 1)
        background.addSubview(bottomSeparator)

        footer.frame = NSRect(x: 0, y: 0, width: size.width, height: Theme.footerHeight)
        background.addSubview(footer)
        for (key, action) in [("↩", "Copy"), ("⌘S", "Save"), ("⌘D", "Favorite"), ("esc", "Close")] {
            let hint = KeyHintView(key: key, action: action)
            footer.addSubview(hint)
            hints.append(hint)
        }
        layoutHints()

        gearButton.isBordered = false
        gearButton.title = ""
        gearButton.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Settings")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .medium))
        gearButton.contentTintColor = .secondaryLabelColor
        gearButton.toolTip = "Settings (⌘,)"
        gearButton.target = self
        gearButton.action = #selector(openSettings)
        gearButton.frame = NSRect(x: size.width - 16 - 22, y: (Theme.footerHeight - 22) / 2, width: 22, height: 22)
        gearButton.setAccessibilityLabel("Settings")
        footer.addSubview(gearButton)

        attribution.stringValue = "via \(model.provider.displayName)"
        attribution.font = Theme.font(11.5, .regular)
        attribution.textColor = .secondaryLabelColor
        attribution.sizeToFit()
        attribution.frame.origin = NSPoint(x: gearButton.frame.minX - 10 - attribution.frame.width,
                                           y: (Theme.footerHeight - attribution.frame.height) / 2)
        footer.addSubview(attribution)

        statusLabel.font = Theme.font(12, .medium)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .right
        statusLabel.lineBreakMode = .byTruncatingTail
        footer.addSubview(statusLabel)
        layoutHints()

        background.addSubview(toast)
    }

    // MARK: Show / hide

    func toggle() {
        if panel.isVisible { hide() } else { show() }
    }

    /// Pays the one-off costs of a window's first appearance (backing store,
    /// first layout, first draw) at launch, invisibly, so that the first
    /// summon is as fast as every later one.
    func prewarm() {
        guard !panel.isVisible else { return }
        position()
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        panel.orderOut(nil)
        panel.ignoresMouseEvents = false
        panel.alphaValue = 1
    }

    func show() {
        let start = CACurrentMediaTime()

        // Everything below may change model state several times; draw once.
        isRenderSuspended = true
        // A copy ends the errand, and so does a long absence: start fresh.
        if clearOnNextShow || Date().timeIntervalSince(hiddenAt) > 20 {
            if !field.stringValue.isEmpty {
                field.stringValue = ""
                model.setQuery("")
            }
            displayedKey = "" // back to the top of the home grid
            needsRender = true
        }
        clearOnNextShow = false
        toast.dismiss(animated: false)

        Net.warmConnections()
        let provider = model.provider
        Task.detached(priority: .userInitiated) { await provider.prepare() }
        model.loadTrending()
        // Reopening on a failure should try again, not show the same error.
        if model.isSearching, case .failed = model.phase { model.retry() }
        isRenderSuspended = false
        // Nothing to rebuild unless something changed: the views are kept
        // alive precisely so that showing is cheap.
        if needsRender { render() }
        unloadWork?.cancel()
        if playersUnloaded {
            playersUnloaded = false
            grid.reloadVisiblePreviews()
        }

        position()
        AnimationClock.shared.setPaused(false)
        // Deliberately no NSApp.activate: the previous app must stay
        // frontmost so that ⌘V goes to it the moment we close.
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        panel.displayIfNeeded()
        installClickMonitor()
        schedulePrefetch()
        DispatchQueue.main.async {
            Timings.shared.record("hotkey-to-shown", since: start)
        }
    }

    /// Hides the panel. A copy that is still downloading is not abandoned:
    /// Return was pressed, so it finishes in the background and the HUD
    /// confirms it. Players keep their current frame, so the next summon
    /// shows the grid as it was instead of placeholders.
    func hide() {
        guard panel.isVisible else { return }
        clearQueuedReturn()
        prefetchWork?.cancel()
        media.cancelIfUnclaimed(prefetch)
        prefetch = nil
        removeClickMonitor()
        panel.orderOut(nil)
        hiddenAt = Date()
        AnimationClock.shared.setPaused(true)
        media.pruneCache()

        // After a minute out of sight, give the decoders back. The tiles keep
        // their last frame, so the next summon still opens on pictures.
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.panel.isVisible, self.pendingCopy == nil else { return }
            self.grid.unloadPlayers()
            self.playersUnloaded = true
        }
        unloadWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: work)
    }

    /// Developer tools: make the next show behave like one after a long absence.
    func simulateLongAbsence() { hiddenAt = .distantPast }

    /// Centered horizontally in the upper third of the screen under the mouse.
    private func position() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let size = panel.frame.size
        let top = visible.maxY - max((visible.height - size.height) * 0.22, 8)
        let origin = NSPoint(x: (visible.midX - size.width / 2).rounded(),
                             y: max((top - size.height).rounded(), visible.minY))
        panel.setFrameOrigin(origin)
    }

    private func installClickMonitor() {
        guard globalClickMonitor == nil else { return }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.hide()
        }
    }

    private func removeClickMonitor() {
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        globalClickMonitor = nil
    }

    func windowDidResignKey(_ notification: Notification) {
        // Clicking another window, switching Spaces, opening Settings.
        hide()
    }

    // MARK: Rendering model state

    private enum Content {
        case grid([GridSection], key: String, dimmed: Bool)
        case skeleton
        case message(symbol: String, title: String, detail: String, action: String?)
    }

    private func homeSections() -> [GridSection] {
        [
            GridSection(kind: .favorites, title: "Favorites", items: library.favorites, isCompact: true),
            GridSection(kind: .recents, title: "Recently copied", items: library.recents, maxRows: 2,
                        isCompact: true),
            GridSection(kind: .trending, title: "Trending", items: model.trending,
                        hasMore: model.trendingNext != nil)
        ]
    }

    private func currentContent() -> Content {
        if let override {
            switch override {
            case .skeleton: return .skeleton
            case .downloading: break
            }
        }
        if model.isSearching {
            switch model.phase {
            case .loading, .idle:
                if model.results.isEmpty { return .skeleton }
                return .grid([GridSection(kind: .results, title: nil, items: model.results,
                                          hasMore: model.resultsNext != nil)],
                             key: "q:" + model.resultsQuery, dimmed: true)
            case .loaded:
                if model.results.isEmpty {
                    return .message(symbol: "magnifyingglass",
                                    title: "No GIFs for “\(Self.shortened(model.query))”",
                                    detail: "Try fewer words or a different way of saying it.", action: nil)
                }
                return .grid([GridSection(kind: .results, title: nil, items: model.results,
                                          hasMore: model.resultsNext != nil)],
                             key: "q:" + model.resultsQuery, dimmed: false)
            case .failed(let error):
                return failureContent(error)
            }
        }
        let sections = homeSections().filter { !$0.items.isEmpty }
        if sections.isEmpty {
            switch model.trendingPhase {
            case .failed(let error): return failureContent(error)
            default: return .skeleton
            }
        }
        return .grid(sections, key: "home", dimmed: false)
    }

    private func failureContent(_ error: ProviderError) -> Content {
        .message(symbol: error == .offline ? "wifi.slash" : "exclamationmark.triangle",
                 title: error.title, detail: error.detail, action: "Try again  ↩")
    }

    private static func shortened(_ text: String) -> String {
        text.count > 40 ? String(text.prefix(40)) + "…" : text
    }

    private func render() {
        guard !isRenderSuspended else {
            needsRender = true
            return
        }
        needsRender = false
        let content = currentContent()
        currentMessageHasAction = false
        switch content {
        case .grid(let sections, let key, let dimmed):
            let reset = key != displayedKey
            displayedKey = key
            grid.setSections(sections, resetSelection: reset)
            grid.setDimmed(dimmed)
            grid.scrollView.isHidden = false
            skeleton.isHidden = true
            message.isHidden = true
        case .skeleton:
            displayedKey = ""
            grid.scrollView.isHidden = true
            skeleton.isHidden = false
            message.isHidden = true
        case .message(let symbol, let title, let detail, let action):
            displayedKey = ""
            grid.scrollView.isHidden = true
            skeleton.isHidden = true
            message.isHidden = false
            message.show(symbol: symbol, title: title, detail: detail, actionTitle: action)
            currentMessageHasAction = action != nil
        }
        resolveQueuedReturn()

        let busy = model.phase == .loading || model.isLoadingMore
            || (!model.isSearching && model.trendingPhase == .loading)
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        refreshStatus()
        if case .downloading(let fraction)? = override, let item = grid.selectedItem {
            grid.setProgress(fraction, for: item.id)
            statusLabel.stringValue = "Copying… \(Int(fraction * 100))%"
            statusLabel.textColor = .labelColor
            hints[0].setAction("Copying…")
            hints[3].setAction("Cancel")
            layoutHints()
        }
    }

    private func libraryChanged() {
        // Favorites and recents only show on the home grid; in search results
        // just the star badges need refreshing.
        if model.isSearching { grid.refreshVisibleCells() } else { render() }
    }

    private func refreshStatus() {
        defer { refreshHints() }
        if let pendingCopy {
            let percent = Int(pendingCopy.download.fraction * 100)
            statusLabel.stringValue = "Copying… \(percent)%"
            statusLabel.textColor = .labelColor
            return
        }
        if queuedReturnQuery != nil {
            statusLabel.stringValue = "Copying the first result…"
            statusLabel.textColor = .labelColor
            return
        }
        statusLabel.textColor = .secondaryLabelColor
        if !model.isSearching, case .failed(let error) = model.trendingPhase, !grid.isEmpty, !grid.scrollView.isHidden {
            statusLabel.stringValue = error == .offline ? "Offline — showing saved GIFs" : "Trending is unavailable"
        } else if let item = actionableItem(), !item.title.isEmpty {
            // What Return will copy.
            statusLabel.stringValue = item.title
        } else {
            statusLabel.stringValue = ""
        }
    }

    /// The footer says what the keys do *now*: hints dim when there is
    /// nothing to act on, ⌘D names the direction it will go, and esc names
    /// the step it will take.
    private func refreshHints() {
        guard hints.count == 4 else { return }
        let item = actionableItem()
        let pending = pendingCopy != nil
        let canRetry = currentMessageHasAction && !message.isHidden
        hints[0].setAction(pending ? "Copying…" : (canRetry ? "Try again" : "Copy"))
        hints[0].isDimmed = !pending && !canRetry && item == nil && queuedReturnQuery == nil
        hints[1].isDimmed = item == nil
        hints[2].setAction(item.map { library.isFavorite($0.id) } == true ? "Unfavorite" : "Favorite")
        hints[2].isDimmed = item == nil
        hints[3].setAction(pending ? "Cancel" : (field.stringValue.isEmpty ? "Close" : "Clear"))
        layoutHints()
    }

    private func layoutHints() {
        var x: CGFloat = 16
        for hint in hints {
            hint.frame.origin = NSPoint(x: x, y: (Theme.footerHeight - 18) / 2)
            x = hint.frame.maxX + 14
        }
        statusLabel.frame = NSRect(x: x, y: (Theme.footerHeight - 16) / 2,
                                   width: max(attribution.frame.minX - 14 - x, 0), height: 16)
    }

    // MARK: Keyboard

    func controlTextDidChange(_ notification: Notification) {
        clearQueuedReturn()
        model.setQuery(field.stringValue)
        refreshHints()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // While an input method is composing, the keys belong to it.
        if textView.hasMarkedText() { return false }
        // While a copy is downloading only Esc does anything: a stray arrow
        // or Return must not cancel or restart it.
        if pendingCopy != nil, selector != #selector(NSResponder.cancelOperation(_:)) { return true }
        switch selector {
        case #selector(NSResponder.moveLeft(_:)), #selector(NSResponder.insertBacktab(_:)):
            moveSelection(.left)
        case #selector(NSResponder.moveRight(_:)), #selector(NSResponder.insertTab(_:)):
            moveSelection(.right)
        case #selector(NSResponder.moveUp(_:)):
            moveSelection(.up)
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(.down)
        case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)):
            moveSelection(.pageUp)
        case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)):
            moveSelection(.pageDown)
        case #selector(NSResponder.moveToBeginningOfDocument(_:)), #selector(NSResponder.scrollToBeginningOfDocument(_:)):
            moveSelection(.first)
        case #selector(NSResponder.moveToEndOfDocument(_:)), #selector(NSResponder.scrollToEndOfDocument(_:)):
            moveSelection(.last)
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            activateSelection()
        case #selector(NSResponder.cancelOperation(_:)):
            escape()
        default:
            return false
        }
        return true
    }

    private func moveSelection(_ direction: GridController.Direction) {
        guard !grid.scrollView.isHidden else { return }
        clearQueuedReturn()
        grid.moveSelection(direction)
    }

    /// Esc: cancel a copy in progress, else clear the query, else close.
    private func escape() {
        if pendingCopy != nil {
            cancelPendingCopy(silently: false)
        } else if queuedReturnQuery != nil {
            clearQueuedReturn()
        } else if !field.stringValue.isEmpty {
            field.stringValue = ""
            model.setQuery("")
        } else {
            hide()
        }
    }

    private func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        switch key {
        case "s":
            if let item = actionableItem() { save(item) }
            return true
        case "d":
            if let item = actionableItem() { toggleFavorite(item) }
            return true
        case ",":
            openSettings()
            return true
        case "c":
            // With no text selected in the field, ⌘C means "copy the GIF".
            guard (field.currentEditor()?.selectedRange.length ?? 0) == 0 else { return false }
            activateSelection()
            return true
        case "w":
            hide()
            return true
        default:
            return false
        }
    }

    /// The selected GIF, unless the grid is hidden or showing results for a
    /// query that has since changed.
    private func actionableItem() -> GIFItem? {
        guard !grid.scrollView.isHidden, !model.resultsAreStale else { return nil }
        return grid.selectedItem
    }

    private func activateSelection() {
        if let item = actionableItem() {
            copy(item)
        } else if currentMessageHasAction, !message.isHidden {
            model.retry()
        } else if model.isSearching, model.phase == .loading {
            // Type, Return, done: remember the Return and copy the first
            // result of this query the moment it arrives.
            queuedReturnQuery = model.query
            queuedReturnTimeout?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.clearQueuedReturn() }
            queuedReturnTimeout = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
            refreshStatus()
        }
    }

    private func clearQueuedReturn() {
        guard queuedReturnQuery != nil else { return }
        queuedReturnQuery = nil
        queuedReturnTimeout?.cancel()
        refreshStatus()
    }

    private func resolveQueuedReturn() {
        guard let queued = queuedReturnQuery, model.phase != .loading else { return }
        clearQueuedReturn()
        if model.phase == .loaded, model.resultsQuery == queued, let item = actionableItem() {
            copy(item)
        }
    }

    // MARK: Prefetch

    /// Once the selection has been still for 150 ms, start downloading its
    /// full GIF so that Return is instant. Moving on cancels it, so arrowing
    /// along a row does not pull megabytes per step.
    private func schedulePrefetch() {
        prefetchWork?.cancel()
        let selected = actionableItem()
        if let prefetch, prefetch.item.id != selected?.id {
            media.cancelIfUnclaimed(prefetch)
            self.prefetch = nil
        }
        guard let selected, panel.isVisible || prefetchesWhileHidden, prefetch?.item.id != selected.id else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.actionableItem()?.id == selected.id else { return }
            self.prefetch = self.media.download(selected)
        }
        prefetchWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// Timing tools drive the panel without always having it on screen.
    var prefetchesWhileHidden = false
    var currentPrefetch: GIFDownload? { prefetch }

    // MARK: Actions

    func copy(_ item: GIFItem) {
        let start = CACurrentMediaTime()
        cancelPendingCopy(silently: true)
        let download = media.download(item)
        switch download.state {
        case .finished(let url):
            finishCopy(item, file: url, start: start, wasReady: true)
        case .failed(let error):
            copyFailed(error)
        case .running:
            download.claim()
            grid.setProgress(download.fraction, for: item.id)
            let token = download.observe { [weak self] download in
                guard let self, self.pendingCopy?.download === download else { return }
                switch download.state {
                case .running(let fraction):
                    self.grid.setProgress(fraction, for: item.id)
                    self.refreshStatus()
                case .finished(let url):
                    self.pendingCopy = nil
                    self.grid.clearProgress()
                    self.finishCopy(item, file: url, start: start, wasReady: false)
                case .failed(let error):
                    self.pendingCopy = nil
                    self.grid.clearProgress()
                    self.refreshStatus()
                    self.copyFailed(error)
                }
            }
            pendingCopy = (item, download, token, start)
            refreshStatus()
        }
    }

    private func finishCopy(_ item: GIFItem, file: URL, start: CFTimeInterval, wasReady: Bool) {
        let target = media.clipboardFile(for: item, source: file)
        guard Clipboard.copyFile(target, to: pasteboard) else {
            report(symbol: "exclamationmark.triangle.fill", text: "Couldn’t write to the clipboard", isError: true)
            return
        }
        media.touch(target)
        Timings.shared.record(wasReady ? "return-to-clipboard" : "return-to-clipboard-after-download",
                              since: start, note: item.filename)
        clearOnNextShow = true
        let anchor = panel.frame
        hide()
        refreshStatus()
        if showsHUD { HUD.shared.show(symbol: "checkmark.circle.fill", text: "Copied — ⌘V to paste", over: anchor) }
        library.addRecent(item)
        onCopied?(item, target)
    }

    private func copyFailed(_ error: Error) {
        if case MediaError.cancelled = error { return }
        let text = Net.isConnectivityError(error) ? "Couldn’t download — check your connection"
                                                  : "Couldn’t download that GIF"
        report(symbol: "exclamationmark.triangle.fill", text: text, isError: true, duration: 2.4)
    }

    /// Confirms or reports something: in the panel when it is on screen, and
    /// through the HUD when it is not (a download that finished after the
    /// panel closed, or a system prompt that took the panel's focus).
    private func report(symbol: String, text: String, isError: Bool = false, duration: TimeInterval = 1.6) {
        if panel.isVisible {
            toast.show(symbol: symbol, text: text, isError: isError, duration: duration)
        } else if showsHUD {
            HUD.shared.show(symbol: symbol, text: text, over: panel.frame)
        }
    }

    private func cancelPendingCopy(silently: Bool) {
        guard let pending = pendingCopy else { return }
        pendingCopy = nil
        pending.download.removeObserver(pending.token)
        pending.download.releaseClaim()
        grid.clearProgress()
        refreshStatus()
        if !silently { toast.show(symbol: "xmark.circle.fill", text: "Copy cancelled", duration: 1.1) }
    }

    func save(_ item: GIFItem) {
        let download = media.download(item)
        download.claim()
        if download.isRunning {
            toast.show(symbol: "arrow.down.circle.fill", text: "Saving…", duration: nil)
        }
        let directory = saveDirectory
        Task { @MainActor [weak self] in
            do {
                let source = try await download.value()
                let destination = try await Task.detached(priority: .userInitiated) { () -> URL in
                    let fm = FileManager.default
                    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
                    let destination = Filename.uniqueURL(for: item.filename, in: directory)
                    try fm.copyItem(at: source, to: destination)
                    return destination
                }.value
                self?.report(symbol: "arrow.down.circle.fill",
                             text: "Saved to \(directory.lastPathComponent) as \(destination.lastPathComponent)",
                             duration: 2.2)
            } catch {
                let text = Net.isConnectivityError(error) ? "Couldn’t download — check your connection"
                                                          : "Couldn’t save that GIF"
                self?.report(symbol: "exclamationmark.triangle.fill", text: text, isError: true, duration: 2.4)
            }
        }
    }

    func toggleFavorite(_ item: GIFItem) {
        let added = library.toggleFavorite(item)
        // Favorites only show with an empty search; say so where it helps.
        let addedText = model.isSearching ? "Added to Favorites — they show when the search is empty"
                                          : "Added to Favorites"
        toast.show(symbol: added ? "star.fill" : "star.slash.fill",
                   text: added ? addedText : "Removed from Favorites", duration: added ? 2.2 : 1.6)
        refreshHints()
    }

    func copyLink(_ item: GIFItem) {
        guard let url = item.pageURL else {
            toast.show(symbol: "exclamationmark.triangle.fill", text: "This GIF has no link", isError: true)
            return
        }
        Clipboard.copyText(url.absoluteString, to: pasteboard)
        let anchor = panel.frame
        hide()
        if showsHUD { HUD.shared.show(symbol: "link.circle.fill", text: "Link copied", over: anchor) }
    }

    @objc private func openSettings() {
        hide()
        onOpenSettings?()
    }

    // MARK: GridControllerDelegate

    func gridDidActivate(_ item: GIFItem) {
        guard !model.resultsAreStale else { return }
        copy(item)
    }

    func gridDidToggleFavorite(_ item: GIFItem) { toggleFavorite(item) }
    func gridDidSave(_ item: GIFItem) { save(item) }

    func gridSelectionDidChange() {
        schedulePrefetch()
        refreshStatus()
    }

    func gridDidNearEnd() {
        model.loadMore()
    }

    func gridMenu(for item: GIFItem) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ symbol: String, _ key: String, _ action: @escaping () -> Void) {
            let entry = ClosureMenuItem(title: title, keyEquivalent: key, handler: action)
            entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(entry)
        }
        add("Copy GIF", "doc.on.doc", "") { [weak self] in self?.copy(item) }
        add("Save to Desktop", "arrow.down.to.line", "s") { [weak self] in self?.save(item) }
        add(library.isFavorite(item.id) ? "Remove from Favorites" : "Add to Favorites",
            library.isFavorite(item.id) ? "star.slash" : "star", "d") { [weak self] in self?.toggleFavorite(item) }
        menu.addItem(.separator())
        add("Copy Link", "link", "") { [weak self] in self?.copyLink(item) }
        return menu
    }

    // MARK: Developer-tool hooks

    /// Types into the search field the way a user would.
    func simulateTyping(_ text: String) {
        field.stringValue = text
        model.setQuery(text)
    }

    func simulateReturn() { activateSelection() }
    func simulateMove(_ direction: GridController.Direction) { moveSelection(direction) }
    func showToastForSnapshot(symbol: String, text: String) { toast.show(symbol: symbol, text: text, duration: nil) }
    var rootView: NSView { background }
    var fieldText: String { field.stringValue }
    var isCopyPending: Bool { pendingCopy != nil }
    func moveCaretToEnd() {
        field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
    }
}

/// An NSMenuItem that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, keyEquivalent: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: keyEquivalent)
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func run() { handler() }
}
