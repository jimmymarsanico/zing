import AppKit

/// The menu bar glyph: a solid lightning bolt, drawn by hand at 18×18 so it
/// sits correctly in the menu bar slot and stays crisp at any scale.
enum StatusIcon {
    /// The bolt outline in an 18×18 box (y up). Shared with the app icon's
    /// proportions: a chunky, slightly leaning zig-zag.
    static func boltPath(in rect: NSRect) -> NSBezierPath {
        // Unit-square points, top to bottom.
        let points: [(CGFloat, CGFloat)] = [
            (0.62, 1.00), (0.16, 0.44), (0.45, 0.44), (0.34, 0.00),
            (0.84, 0.60), (0.54, 0.60), (0.70, 1.00)
        ]
        let path = NSBezierPath()
        for (index, point) in points.enumerated() {
            let p = NSPoint(x: rect.minX + point.0 * rect.width, y: rect.minY + point.1 * rect.height)
            if index == 0 { path.move(to: p) } else { path.line(to: p) }
        }
        path.close()
        path.lineJoinStyle = .round
        return path
    }

    static let bolt: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setFill()
            NSColor.black.setStroke()
            let path = boltPath(in: NSRect(x: 2.6, y: 1.4, width: 12.8, height: 15.2))
            path.lineWidth = 1.2 // rounds the points slightly
            path.fill()
            path.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Zing"
        return image
    }()
}
