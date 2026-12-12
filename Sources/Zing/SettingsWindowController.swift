import AppKit
import SwiftUI

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let didCloseNotification = Notification.Name("ZingSettingsDidClose")
    static let willShowNotification = Notification.Name("ZingSettingsWillShow")

    convenience init(onClearRecents: @escaping () -> Void, onTryIt: @escaping () -> Void) {
        let view = SettingsView(onClearRecents: onClearRecents, onTryIt: onTryIt)
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "Zing Settings"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        self.init(window: window)
        window.delegate = self
    }

    var isOpen: Bool { window?.isVisible == true }

    func show() {
        if window?.isVisible != true {
            window?.center()
            NotificationCenter.default.post(name: Self.willShowNotification, object: nil)
        }
        // Activating is right for Settings (it is a normal window); it is
        // only the search panel that must never activate the app.
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func closeIfOpen() {
        if isOpen { window?.close() }
    }

    /// Closing the last window of a menu bar app leaves the app active with
    /// nothing on screen, and ⌘V would then go nowhere. Hand focus back to
    /// whatever was in front before Settings opened.
    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.post(name: Self.didCloseNotification, object: nil)
        DispatchQueue.main.async {
            if NSApp.isActive { NSApp.hide(nil) }
        }
    }
}
