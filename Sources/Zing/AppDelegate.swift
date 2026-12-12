import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    static let toggleNotification = Notification.Name("com.jimmymarsanico.Zing.toggle")
    static let toggledNotification = Notification.Name("com.jimmymarsanico.Zing.toggled")

    private var statusItem: NSStatusItem!
    private var panelController: PanelController!
    /// Built on first use; `settingsIsOpen` asks without building it, so a
    /// summon never pays for constructing a window it does not need.
    private var settingsStorage: SettingsWindowController?
    private var settingsWindowController: SettingsWindowController {
        if let settingsStorage { return settingsStorage }
        let controller = SettingsWindowController(
            onClearRecents: { Library.shared.clearRecents() },
            onTryIt: { [weak self] in self?.tryIt() })
        settingsStorage = controller
        return controller
    }
    private var settingsIsOpen: Bool { settingsStorage?.isOpen == true }

    // MARK: - NSApplicationDelegate

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = StatusIcon.bolt
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("Zing")
        }

        // Build the panel now and keep it alive: summoning it later is then
        // just ordering a window front.
        panelController = PanelController(provider: TenorProvider())
        panelController.onOpenSettings = { [weak self] in self?.openSettings() }
        panelController.model.loadTrending()
        Task.detached(priority: .utility) { [provider = panelController.model.provider] in
            await provider.prepare()
        }
        Net.warmConnections()
        MediaStore.shared.pruneCache()
        DispatchQueue.main.async { [weak self] in self?.panelController.prewarm() }

        HotkeyCenter.shared.handlers[HotkeyID.summon] = { [weak self] in self?.togglePanel() }
        _ = HotkeyStore.shared // loads (or defaults) and registers the shortcut
        refreshToolTip()

        // `Zing --toggle` from the command line lands here: the same code
        // path as the hotkey, for testing without a keyboard.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(toggleRequested), name: Self.toggleNotification, object: nil,
            suspensionBehavior: .deliverImmediately)

        // First launch: open Settings so the shortcut is discoverable.
        if Prefs.shared.consumeFirstLaunch() {
            openSettings()
        }
    }

    /// Opening Zing again from Finder while it is running shows Settings,
    /// since a menu bar app otherwise appears to do nothing.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !panelController.isVisible { openSettings() }
        return false
    }

    // MARK: - Panel

    private func togglePanel() {
        if panelController.isVisible {
            panelController.hide()
            return
        }
        showPanel()
    }

    /// Shows the panel, first getting Settings out of the way if it is open.
    /// Settings is a normal window that makes Zing the active app; closing it
    /// and hiding the app hands focus back to the app the user was in, which
    /// is where the paste has to land. The panel then opens over that app.
    private func showPanel(then completion: (() -> Void)? = nil) {
        let open = { [weak self] in
            if NSApp.isHidden { NSApp.unhideWithoutActivation() }
            self?.panelController.show()
            completion?()
        }
        if settingsIsOpen || (NSApp.isActive && !panelController.isVisible) {
            settingsStorage?.closeIfOpen()
            NSApp.hide(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: open)
        } else {
            open()
        }
    }

    @objc private func toggleRequested() {
        let reply = { [weak self] in
            // Reply once the show has been timed (it records on the next turn).
            DispatchQueue.main.async {
                DispatchQueue.main.async { self?.postToggleReply() }
            }
        }
        if panelController.isVisible {
            panelController.hide()
            reply()
        } else {
            showPanel(then: reply)
        }
    }

    private func postToggleReply() {
        let visible = panelController.isVisible
        var info: [String: String] = [
            "visible": visible ? "1" : "0",
            "key": panelController.panel.isKeyWindow ? "1" : "0",
            "frontmost": NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        ]
        if visible, let ms = Timings.shared.last["hotkey-to-shown"] {
            info["ms"] = String(format: "%.1f", ms)
        }
        DistributedNotificationCenter.default().postNotificationName(
            Self.toggledNotification, object: nil, userInfo: info, deliverImmediately: true)
    }

    private func tryIt() {
        showPanel()
    }

    // MARK: - Status item

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        let isSecondary = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        if isSecondary {
            showStatusMenu()
            return
        }
        // Pressing the status item while the panel is open makes the panel
        // resign key and close before this action arrives; do not reopen it.
        if !panelController.isVisible, Date().timeIntervalSince(panelController.lastHidden) < 0.35 { return }
        togglePanel()
    }

    private func showStatusMenu() {
        let menu = NSMenu()
        let search = NSMenuItem(title: "Search GIFs", action: #selector(searchFromMenu), keyEquivalent: "")
        search.target = self
        menu.addItem(search)
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Zing", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        // Attach the menu just for this click so left-click stays a toggle.
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func searchFromMenu() {
        if !panelController.isVisible { showPanel() }
    }

    @objc private func openSettings() {
        panelController.hide()
        settingsWindowController.show()
        refreshToolTip()
    }

    private func refreshToolTip() {
        let shortcut = HotkeyStore.shared.summon?.display
        statusItem.button?.toolTip = shortcut.map { "Zing — search GIFs (\($0))" } ?? "Zing — search GIFs"
    }

    // MARK: - Main menu

    /// Never visible (Zing has no Dock icon and never activates for the
    /// panel), but without a standard Edit menu ⌘A, ⌘V, ⌘X and ⌘Z do nothing
    /// in the search field.
    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        // No ⌘Q here on purpose: with the panel open, ⌘Q must not quit Zing.
        appMenu.addItem(NSMenuItem(title: "Quit Zing", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        NSApp.mainMenu = mainMenu
    }
}
