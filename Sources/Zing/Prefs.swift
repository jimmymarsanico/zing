import Foundation

/// The little state that is not a shortcut, a favorite or a recent.
final class Prefs {
    static let shared = Prefs()

    private let defaults = AppEnvironment.current.defaults
    private static let hasLaunchedBefore = "hasLaunchedBefore"

    /// True exactly once, on the very first launch.
    func consumeFirstLaunch() -> Bool {
        guard !defaults.bool(forKey: Self.hasLaunchedBefore) else { return false }
        defaults.set(true, forKey: Self.hasLaunchedBefore)
        return true
    }
}
