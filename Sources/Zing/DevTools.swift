import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Command-line self-tests, in the style of Hoot's and Aux's DevTools.
/// A Carbon hotkey cannot be pressed by a script, so these are how the app's
/// behaviour is actually exercised without a human.
enum DevTools {
    // MARK: - Helpers

    /// Runs async work to completion from synchronous top-level code while
    /// keeping the main run loop (and so the main actor) turning.
    static func await_<T>(timeout: TimeInterval = 60, _ work: @MainActor @escaping () async throws -> T) throws -> T {
        var result: Result<T, Error>?
        Task { @MainActor in
            do { result = .success(try await work()) } catch { result = .failure(error) }
        }
        let deadline = Date().addingTimeInterval(timeout)
        while result == nil, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        guard let result else { throw CocoaError(.userCancelled, userInfo: [NSLocalizedDescriptionKey: "timed out"]) }
        return try result.get()
    }

    /// Spins the run loop until `condition` holds or the timeout passes.
    @discardableResult
    static func wait(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline { return false }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
        }
        return true
    }

    static func spin(_ seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
        }
    }

    /// The saved Tenor responses used by the offline checks. They ship inside
    /// the app bundle (Resources/Fixtures) and live in Tests/ZingTests/Fixtures.
    static func fixturesDirectory() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let override = ProcessInfo.processInfo.environment["ZING_FIXTURES"] {
            candidates.append(URL(fileURLWithPath: override))
        }
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("Fixtures"))
        }
        // A bare `swift build` binary: walk up to the package root.
        var directory = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<6 {
            candidates.append(directory.appendingPathComponent("Tests/ZingTests/Fixtures"))
            directory = directory.deletingLastPathComponent()
        }
        candidates.append(URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Tests/ZingTests/Fixtures"))
        return candidates.first { fm.fileExists(atPath: $0.appendingPathComponent("search.json").path) }
    }

    /// Writes a small animated GIF (a bolt-yellow square crossing an ink
    /// field) so the clipboard check has a real multi-frame file offline.
    @discardableResult
    static func writeFixtureGIF(to url: URL, frames: Int = 6, size: Int = 48) -> Bool {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString,
                                                                frames, nil) else { return false }
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ] as CFDictionary)
        for frame in 0..<frames {
            guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.setFillColor(Theme.ink.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: size, height: size))
            context.setFillColor(Theme.bolt.cgColor)
            let step = CGFloat(size - 16) / CGFloat(max(frames - 1, 1))
            context.fill(CGRect(x: CGFloat(frame) * step, y: CGFloat(size) / 2 - 8, width: 16, height: 16))
            guard let image = context.makeImage() else { return false }
            CGImageDestinationAddImage(destination, image, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.08]
            ] as CFDictionary)
        }
        return CGImageDestinationFinalize(destination)
    }

    static func privatePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("com.jimmymarsanico.Zing.devtools.\(getpid()).\(UUID().uuidString)"))
    }

    // MARK: - --toggle

    /// `Zing --toggle`: asks the running instance to show or hide its panel
    /// through the hotkey's code path, and prints what happened.
    static func sendToggle() -> Int32 {
        let center = DistributedNotificationCenter.default()
        var reply: [AnyHashable: Any]?
        let observer = center.addObserver(forName: AppDelegate.toggledNotification, object: nil, queue: .main) {
            reply = $0.userInfo ?? [:]
        }
        defer { center.removeObserver(observer) }
        center.postNotificationName(AppDelegate.toggleNotification, object: nil, userInfo: nil,
                                    deliverImmediately: true)
        guard wait(timeout: 3, { reply != nil }), let reply else {
            print("toggle: no reply — is Zing running?")
            return 1
        }
        let visible = (reply["visible"] as? String) == "1"
        var line = "toggle: panel \(visible ? "shown" : "hidden")"
        if visible {
            line += ", key window: \((reply["key"] as? String) == "1" ? "yes" : "NO")"
            if let ms = reply["ms"] as? String { line += ", shown in \(ms) ms" }
        }
        line += ", Zing active: \((reply["zingActive"] as? String) == "1" ? "yes" : "no")"
        line += ", frontmost app: \(reply["frontmost"] as? String ?? "?")"
        print(line)
        return 0
    }

    // MARK: - --dump-icons

    /// `Zing --dump-icons <dir>`: renders the menu bar glyph (as it appears on
    /// light and dark menu bars) and the app icon to PNGs.
    static func dumpIcons(to directory: String) -> Int32 {
        let dir = URL(fileURLWithPath: directory, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for (name, background, foreground) in [("light", NSColor(white: 0.93, alpha: 1), NSColor.black),
                                                   ("dark", NSColor(white: 0.13, alpha: 1), NSColor.white)] {
                let scale: CGFloat = 8
                let size = NSSize(width: 18 * scale * 3, height: 18 * scale * 1.4)
                let image = NSImage(size: size, flipped: false) { rect in
                    background.setFill()
                    rect.fill()
                    let glyphRect = NSRect(x: rect.midX - 9 * scale, y: rect.midY - 9 * scale,
                                           width: 18 * scale, height: 18 * scale)
                    // Tint the template the way the menu bar would.
                    let tinted = NSImage(size: glyphRect.size, flipped: false) { inner in
                        StatusIcon.bolt.draw(in: inner)
                        foreground.set()
                        inner.fill(using: .sourceAtop)
                        return true
                    }
                    tinted.draw(in: glyphRect)
                    return true
                }
                try writePNG(image, to: dir.appendingPathComponent("menubar-bolt-\(name).png"), pixelSize: size)
            }
            try writePNG(NSApp.applicationIconImage, to: dir.appendingPathComponent("app-icon.png"),
                         pixelSize: NSSize(width: 512, height: 512))
        } catch {
            print("dump-icons: \(error.localizedDescription)")
            return 1
        }
        print("dump-icons: wrote menubar-bolt-{light,dark}.png and app-icon.png to \(dir.path)")
        return 0
    }

    static func writePNG(_ image: NSImage, to url: URL, pixelSize: NSSize) throws {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(pixelSize.width),
                                         pixelsHigh: Int(pixelSize.height), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else {
            throw CocoaError(.fileWriteUnknown)
        }
        rep.size = pixelSize
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: pixelSize))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try data.write(to: url)
    }
}

extension DevTools {
    static func snapshot(to directory: String, query: String, dark: Bool) -> Int32 { 2 }
    static func runTimings(query: String) -> Int32 { 2 }
}
