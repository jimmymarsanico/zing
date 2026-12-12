import AppKit
import SwiftUI

/// A volume-HUD-style overlay confirming a copy (the panel has already
/// closed, so the confirmation has to live somewhere else). No notification
/// permissions, nothing lands in Notification Center — it just fades away.
final class HUD {
    static let shared = HUD()

    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?

    /// - Parameter anchor: where the user was just looking (the panel's
    ///   frame); the HUD appears centred there. Nil uses the lower middle of
    ///   the screen under the mouse.
    func show(symbol: String, text: String, over anchor: NSRect? = nil) {
        hideWork?.cancel()
        panel?.orderOut(nil)
        panel = nil

        let view = NSHostingView(rootView: HUDView(symbol: symbol, text: text))
        view.setFrameSize(view.fittingSize)

        let panel = NSPanel(contentRect: view.frame,
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .transient]
        panel.contentView = view

        if let anchor, anchor.width > 0 {
            panel.setFrameOrigin(NSPoint(x: anchor.midX - view.frame.width / 2,
                                         y: anchor.midY - view.frame.height / 2))
        } else {
            let mouse = NSEvent.mouseLocation
            if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main {
                let visible = screen.visibleFrame
                panel.setFrameOrigin(NSPoint(x: visible.midX - view.frame.width / 2, y: visible.minY + 140))
            }
        }

        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().alphaValue = 1
        }
        self.panel = panel

        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    private func hide() {
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.35
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            panel.orderOut(nil)
            if self?.panel === panel { self?.panel = nil }
        })
    }
}

private struct HUDView: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .medium))
                .foregroundColor(Color(nsColor: Theme.bolt))
            Text(text)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .lineLimit(1)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
        .foregroundColor(.white)
        // An explicit dark plate rather than a material: legible over any
        // backdrop, light or dark.
        .background(Color(nsColor: Theme.ink).opacity(0.94), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
    }
}
