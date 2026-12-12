#!/usr/bin/env swift
//
// Draws Zing's icon from scratch: a chunky bolt-yellow lightning bolt with an
// ink outline and a hard comic-book shadow, bursting out of a magenta field.
//
// Writes:
//   assets/icon-master.png   1024 px artwork, full-bleed square
//   assets/logo.png          512 px, on the macOS icon grid (rounded, margins)
//   Support/AppIcon.icns     every size macOS wants
//
// Usage (from the repo root): swift Scripts/make_icon.swift

import AppKit
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: sRGB, components: [
        CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255, alpha
    ])!
}

let bolt = color(0xFFD60A)
let boltHighlight = color(0xFFF27A)
let ink = color(0x1B1033)
let magenta = color(0xFF2E7E)
let plum = color(0xA81CA3)

/// The same zig-zag as the menu bar glyph (Sources/Zing/StatusIcon.swift).
func boltPath(in rect: CGRect) -> CGPath {
    let points: [(CGFloat, CGFloat)] = [
        (0.62, 1.00), (0.16, 0.44), (0.45, 0.44), (0.34, 0.00),
        (0.84, 0.60), (0.54, 0.60), (0.70, 1.00)
    ]
    let path = CGMutablePath()
    for (index, point) in points.enumerated() {
        let p = CGPoint(x: rect.minX + point.0 * rect.width, y: rect.minY + point.1 * rect.height)
        if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
    }
    path.closeSubpath()
    return path
}

/// A comic "pow" burst: a star with alternating long and short points.
func burstPath(center: CGPoint, outer: CGFloat, inner: CGFloat, points: Int) -> CGPath {
    let path = CGMutablePath()
    for i in 0..<(points * 2) {
        let angle = CGFloat(i) * .pi / CGFloat(points) + .pi / 2
        let wobble: CGFloat = (i / 2) % 2 == 0 ? 1.0 : 0.9
        let radius = i % 2 == 0 ? outer * wobble : inner
        let p = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
        if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
    }
    path.closeSubpath()
    return path
}

/// Full-bleed square artwork at `size` pixels.
func drawArtwork(_ ctx: CGContext, size: CGFloat) {
    let rect = CGRect(x: 0, y: 0, width: size, height: size)

    // Field: magenta at the top-left falling to plum at the bottom-right.
    let gradient = CGGradient(colorsSpace: sRGB, colors: [color(0xFF4F8F), magenta, plum] as CFArray,
                              locations: [0, 0.45, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: size), end: CGPoint(x: size, y: 0), options: [])

    // A soft glow behind the burst.
    let glow = CGGradient(colorsSpace: sRGB, colors: [color(0xFFFFFF, 0.30), color(0xFFFFFF, 0)] as CFArray,
                          locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: size * 0.5, y: size * 0.52), startRadius: 0,
                           endCenter: CGPoint(x: size * 0.5, y: size * 0.52), endRadius: size * 0.55, options: [])

    // The burst.
    let center = CGPoint(x: size * 0.5, y: size * 0.5)
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.rotate(by: -0.12)
    ctx.translateBy(x: -center.x, y: -center.y)
    ctx.addPath(burstPath(center: center, outer: size * 0.46, inner: size * 0.33, points: 12))
    ctx.setFillColor(color(0xFFFFFF, 0.20))
    ctx.fillPath()
    ctx.restoreGState()

    // The bolt: hard shadow, ink outline, yellow fill, a highlight facet.
    let boltRect = CGRect(x: size * 0.215, y: size * 0.12, width: size * 0.57, height: size * 0.76)
    let path = boltPath(in: boltRect)
    let outline = size * 0.052

    ctx.saveGState()
    ctx.translateBy(x: size * 0.03, y: -size * 0.034)
    ctx.addPath(path)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(outline)
    ctx.setStrokeColor(color(0x1B1033, 0.55))
    ctx.setFillColor(color(0x1B1033, 0.55))
    ctx.drawPath(using: .fillStroke)
    ctx.restoreGState()

    ctx.addPath(path)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(outline)
    ctx.setStrokeColor(ink)
    ctx.strokePath()

    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let fill = CGGradient(colorsSpace: sRGB, colors: [boltHighlight, bolt, color(0xFFB800)] as CFArray,
                          locations: [0, 0.5, 1])!
    ctx.drawLinearGradient(fill, start: CGPoint(x: boltRect.minX, y: boltRect.maxY),
                           end: CGPoint(x: boltRect.maxX, y: boltRect.minY), options: [])
    ctx.restoreGState()

    _ = rect
}

func makeContext(_ pixels: Int) -> CGContext {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                        space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    return ctx
}

/// The square master.
func renderMaster(_ pixels: Int) -> CGImage {
    let ctx = makeContext(pixels)
    drawArtwork(ctx, size: CGFloat(pixels))
    return ctx.makeImage()!
}

/// The master on the standard macOS icon grid: a rounded square with a
/// transparent margin and a soft drop shadow.
func renderIcon(_ pixels: Int) -> CGImage {
    let ctx = makeContext(pixels)
    let size = CGFloat(pixels)
    let margin = size * 100 / 1024
    let content = size * 824 / 1024
    let radius = size * 185 / 1024
    let shape = CGPath(roundedRect: CGRect(x: margin, y: margin, width: content, height: content),
                       cornerWidth: radius, cornerHeight: radius, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -size * 0.012), blur: size * 0.03, color: color(0x000000, 0.35))
    ctx.addPath(shape)
    ctx.setFillColor(plum)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    ctx.translateBy(x: margin, y: margin)
    drawArtwork(ctx, size: content)
    ctx.restoreGState()
    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) {
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
}

do {
    let fm = FileManager.default
    try fm.createDirectory(at: root.appendingPathComponent("assets"), withIntermediateDirectories: true)
    try fm.createDirectory(at: root.appendingPathComponent("Support"), withIntermediateDirectories: true)

    writePNG(renderMaster(1024), to: root.appendingPathComponent("assets/icon-master.png"))
    writePNG(renderIcon(512), to: root.appendingPathComponent("assets/logo.png"))

    let iconset = root.appendingPathComponent("build/AppIcon.iconset")
    try? fm.removeItem(at: iconset)
    try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
    let entries: [(String, Int)] = [
        ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)
    ]
    for (name, pixels) in entries {
        writePNG(renderIcon(pixels), to: iconset.appendingPathComponent(name))
    }

    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    iconutil.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent("Support/AppIcon.icns").path]
    try iconutil.run()
    iconutil.waitUntilExit()
    guard iconutil.terminationStatus == 0 else {
        print("iconutil failed with status \(iconutil.terminationStatus)")
        exit(1)
    }
    print("Wrote assets/icon-master.png, assets/logo.png and Support/AppIcon.icns")
} catch {
    print("make_icon failed: \(error.localizedDescription)")
    exit(1)
}
