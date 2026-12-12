import Foundation

/// Where Zing keeps its state. The running app uses the real locations; the
/// command-line developer tools (`--smoke-test`, `--snapshot`, `--timings`)
/// swap in a throwaway environment so they can never touch the user's
/// settings, recents, favorites, cache or Desktop.
final class AppEnvironment {
    static let bundleID = "com.jimmymarsanico.Zing"

    /// Set once in main.swift before anything else reads it.
    static var current: AppEnvironment = .production()

    let defaults: UserDefaults
    /// Favorites and recents (kept): ~/Library/Application Support/Zing
    let supportDirectory: URL
    /// Downloaded GIFs and HTTP cache (pruned): ~/Library/Caches/com.jimmymarsanico.Zing
    let cacheDirectory: URL
    /// Where ⌘S writes.
    let saveDirectory: URL
    let isIsolated: Bool
    private let defaultsSuite: String?

    private init(defaults: UserDefaults, supportDirectory: URL, cacheDirectory: URL,
                 saveDirectory: URL, isIsolated: Bool, defaultsSuite: String?) {
        self.defaults = defaults
        self.supportDirectory = supportDirectory
        self.cacheDirectory = cacheDirectory
        self.saveDirectory = saveDirectory
        self.isIsolated = isIsolated
        self.defaultsSuite = defaultsSuite
    }

    static func production() -> AppEnvironment {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let support = (fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? home.appendingPathComponent("Library/Application Support"))
            .appendingPathComponent("Zing", isDirectory: true)
        let caches = (fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? home.appendingPathComponent("Library/Caches"))
            .appendingPathComponent(bundleID, isDirectory: true)
        let desktop = fm.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? home.appendingPathComponent("Desktop")
        // A bare binary (swift run) has no bundle identifier; point it at the
        // same defaults domain the bundled app uses.
        let defaults: UserDefaults = Bundle.main.bundleIdentifier == bundleID
            ? .standard
            : (UserDefaults(suiteName: bundleID) ?? .standard)
        return AppEnvironment(defaults: defaults, supportDirectory: support, cacheDirectory: caches,
                              saveDirectory: desktop, isIsolated: false, defaultsSuite: nil)
    }

    /// A scratch environment under the temporary directory. Call `destroy()`
    /// when done.
    static func isolated() -> AppEnvironment {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zing-devtools-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        let suite = "\(bundleID).devtools.\(ProcessInfo.processInfo.processIdentifier)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        return AppEnvironment(defaults: defaults,
                              supportDirectory: root.appendingPathComponent("support", isDirectory: true),
                              cacheDirectory: root.appendingPathComponent("cache", isDirectory: true),
                              saveDirectory: root.appendingPathComponent("saved", isDirectory: true),
                              isIsolated: true, defaultsSuite: suite)
    }

    /// Removes everything an isolated environment created.
    func destroy() {
        guard isIsolated else { return }
        if let defaultsSuite {
            defaults.removePersistentDomain(forName: defaultsSuite)
            defaults.synchronize()
            // removePersistentDomain can leave an empty plist behind.
            let plist = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Preferences/\(defaultsSuite).plist")
            try? FileManager.default.removeItem(at: plist)
        }
        try? FileManager.default.removeItem(at: supportDirectory.deletingLastPathComponent())
    }
}
