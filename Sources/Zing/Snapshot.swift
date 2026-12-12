import AppKit
import SwiftUI

/// A provider that always answers the same way, for rendering the states
/// that are awkward to reach on demand (no results, offline, Tenor changed).
final class StubProvider: GIFProvider, @unchecked Sendable {
    enum Behavior { case empty, offline, unavailable, never }
    let displayName = "Tenor"
    let behavior: Behavior

    init(_ behavior: Behavior) { self.behavior = behavior }

    private func answer() async throws -> GIFPage {
        switch behavior {
        case .empty: return GIFPage(items: [], next: nil)
        case .offline: throw ProviderError.offline
        case .unavailable: throw ProviderError.unavailable("stub")
        case .never:
            try await Task.sleep(nanoseconds: 600 * 1_000_000_000)
            return GIFPage(items: [], next: nil)
        }
    }

    func search(query: String, cursor: String?) async throws -> GIFPage { try await answer() }
    func trending(cursor: String?) async throws -> GIFPage { try await answer() }
}

extension DevTools {
    /// `Zing --snapshot <dir> [query] [--dark]`
    ///
    /// Renders the panel in each of its states to PNGs, offscreen, with
    /// `cacheDisplay(in:to:)`: it works on a window that was never shown and
    /// needs no Screen Recording permission. Vibrancy renders as flat opaque
    /// grey this way, so real contrast over a desktop will differ.
    static func snapshot(to directory: String, query: String, dark: Bool) -> Int32 {
        let dir = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        NSApp.appearance = appearance
        let suffix = dark ? "-dark" : ""
        var written: [String] = []

        func write(_ view: NSView, _ name: String) {
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            // Always render at 2x, whatever display this machine has.
            let scale: CGFloat = 2
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale),
                pixelsHigh: Int(view.bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
            rep.size = view.bounds.size
            view.cacheDisplay(in: view.bounds, to: rep)
            let file = dir.appendingPathComponent("\(name)\(suffix).png")
            if let data = rep.representation(using: .png, properties: [:]), (try? data.write(to: file)) != nil {
                written.append(file.lastPathComponent)
            }
        }

        func makeController(_ provider: GIFProvider) -> PanelController {
            let controller = PanelController(provider: provider)
            controller.pasteboard = privatePasteboard()
            controller.showsHUD = false
            controller.panel.appearance = appearance
            controller.grid.forcesSharpening = true
            return controller
        }

        AnimationClock.shared.setPaused(false)
        let controller = makeController(TenorProvider())

        // Results, first item selected.
        controller.simulateTyping(query)
        let loaded = wait(timeout: 15) { controller.model.phase == .loaded || controller.model.phase != .loading }
        guard loaded, controller.model.phase == .loaded, !controller.model.results.isEmpty else {
            print("snapshot: could not load results for “\(query)” (\(controller.model.phase))")
            return 1
        }
        wait(timeout: 12) { controller.grid.visiblePreviewsReady }
        wait(timeout: 10) { controller.grid.visibleSharpPreviewsReady }
        spin(0.3)
        write(controller.rootView, "results")

        // Selection moved, hover buttons visible.
        controller.simulateMove(.right)
        controller.simulateMove(.right)
        controller.simulateMove(.down)
        controller.grid.forcesHoverOnSelection = true
        controller.grid.refreshVisibleCells()
        spin(0.2)
        write(controller.rootView, "selection")

        // Return pressed before the GIF finished downloading.
        controller.override = .downloading(0.42)
        write(controller.rootView, "downloading")
        controller.override = nil
        controller.grid.clearProgress()

        // A favorite just added.
        let results = controller.model.results
        if let selected = controller.grid.selectedItem {
            controller.toggleFavorite(selected)
            controller.showToastForSnapshot(symbol: "star.fill", text: "Added to Favorites")
            write(controller.rootView, "favorited")
        }
        controller.grid.forcesHoverOnSelection = false

        // Home: favorites, recents, trending.
        for item in results.dropFirst(9).prefix(2) { Library.shared.toggleFavorite(item) }
        for item in results.prefix(7).reversed() { Library.shared.addRecent(item) }
        controller.showToastForSnapshot(symbol: "star.fill", text: "")
        controller.simulateTyping("")
        let home = makeController(TenorProvider())
        home.model.loadTrending()
        wait(timeout: 15) { home.model.trendingPhase == .loaded }
        wait(timeout: 12) { home.grid.visiblePreviewsReady }
        wait(timeout: 10) { home.grid.visibleSharpPreviewsReady }
        spin(0.3)
        write(home.rootView, "home")

        // Loading skeleton.
        let loading = makeController(StubProvider(.never))
        loading.simulateTyping(query)
        spin(0.1)
        write(loading.rootView, "loading")

        // No results, offline, Tenor changed.
        for (name, behavior) in [("no-results", StubProvider.Behavior.empty), ("offline", .offline), ("error", .unavailable)] {
            // These need an empty library so the home grid cannot mask the state.
            let stub = makeController(StubProvider(behavior))
            stub.simulateTyping(name == "no-results" ? "asdfghjkl qwertyuiop" : query)
            wait(timeout: 3) { stub.model.phase != .loading }
            write(stub.rootView, name)
        }

        // Settings.
        let settings = NSHostingView(rootView: SettingsView())
        let size = settings.fittingSize
        let backdrop = NSBox(frame: NSRect(origin: .zero, size: size))
        backdrop.boxType = .custom
        backdrop.borderWidth = 0
        backdrop.fillColor = .windowBackgroundColor
        backdrop.contentViewMargins = .zero
        settings.frame = backdrop.bounds
        backdrop.addSubview(settings)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentView = backdrop
        spin(0.2)
        write(backdrop, "settings")

        print("snapshot: wrote \(written.joined(separator: ", ")) to \(dir.path)")
        return written.isEmpty ? 1 : 0
    }
}
