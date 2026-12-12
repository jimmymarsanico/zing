import AppKit

/// Zing's few visual constants. The GIFs are the loud part; the chrome stays
/// quiet, and the one bold thing is the selection: a bolt-yellow ring with an
/// ink keyline, which reads over light and dark backdrops alike.
enum Theme {
    static let bolt = NSColor(srgbRed: 1.0, green: 0.84, blue: 0.04, alpha: 1)      // #FFD60A
    static let ink = NSColor(srgbRed: 0.106, green: 0.063, blue: 0.2, alpha: 1)     // #1B1033
    static let magenta = NSColor(srgbRed: 1.0, green: 0.18, blue: 0.49, alpha: 1)   // #FF2E7E
    static let plum = NSColor(srgbRed: 0.66, green: 0.11, blue: 0.64, alpha: 1)     // #A81CA3

    static let panelWidth: CGFloat = 720
    static let panelHeight: CGFloat = 520
    static let searchBarHeight: CGFloat = 58
    static let footerHeight: CGFloat = 34
    static let cornerRadius: CGFloat = 16
    static let cellCornerRadius: CGFloat = 9

    /// SF Rounded where available: friendlier than the default, still native.
    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        if let descriptor = base.fontDescriptor.withDesign(.rounded),
           let rounded = NSFont(descriptor: descriptor, size: size) {
            return rounded
        }
        return base
    }

    /// Quiet placeholder tints shown while a preview loads, picked per GIF so
    /// the loading grid has some life without flashing.
    static func placeholder(for id: String, dark: Bool) -> NSColor {
        var hash: UInt64 = 5381
        for byte in id.utf8 { hash = (hash &* 33) ^ UInt64(byte) }
        let hue = CGFloat(hash % 360) / 360
        return NSColor(hue: hue, saturation: dark ? 0.22 : 0.16,
                       brightness: dark ? 0.30 : 0.84, alpha: 1)
    }
}

extension NSView {
    var isDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}
