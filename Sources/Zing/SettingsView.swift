import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @ObservedObject private var store = HotkeyStore.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var recentsCleared = false
    var onClearRecents: () -> Void = {}
    var onTryIt: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Zing")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                    Text("The right GIF, right now.")
                        .foregroundColor(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                step("1", "Press \(store.summon?.display ?? "your shortcut") in any app (or click the bolt in the menu bar).")
                step("2", "Type what you’re after. Arrow keys pick a GIF.")
                step("3", "Press Return to copy it, then ⌘V to paste.")
                step("4", "⌘D favorites a GIF and ⌘S saves it to your Desktop. Favorites and recent copies appear when the search is empty.")
            }

            Divider()

            ShortcutRecorder(label: "Open Zing:", hotkey: $store.summon)
            if store.summon == nil {
                Text("No shortcut set. Zing still opens from the bolt in the menu bar.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Toggle("Launch Zing at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { enabled in
                    setLaunchAtLogin(enabled)
                }

            Divider()

            HStack {
                Button(recentsCleared ? "Recents Cleared" : "Clear Recents") {
                    onClearRecents()
                    recentsCleared = true
                }
                .disabled(recentsCleared)
                Button("Quit Zing") { NSApp.terminate(nil) }
                Spacer()
                Button("Try It") { onTryIt() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onReceive(NotificationCenter.default.publisher(for: SettingsWindowController.willShowNotification)) { _ in
            recentsCleared = false
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private func step(_ number: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(number)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.primary.opacity(0.1)))
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("Zing: launch at login change failed: \(error.localizedDescription)")
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}
