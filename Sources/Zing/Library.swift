import Foundation

/// Favorites and recents: local JSON in Application Support. Main thread only.
final class Library {
    static let shared = Library()

    static let maxRecents = 40

    private(set) var favorites: [GIFItem] = []
    private(set) var recents: [GIFItem] = []
    /// Called after any change, so the panel can refresh its home sections.
    var onChange: (() -> Void)?

    private let directory: URL
    private let media: MediaStore
    private var favoriteIDs = Set<String>()

    private var favoritesURL: URL { directory.appendingPathComponent("favorites.json") }
    private var recentsURL: URL { directory.appendingPathComponent("recents.json") }

    init(environment: AppEnvironment = .current, media: MediaStore = .shared) {
        directory = environment.supportDirectory
        self.media = media
        favorites = Self.load(favoritesURL)
        recents = Self.load(recentsURL)
        favoriteIDs = Set(favorites.map(\.id))
        // Finish any favorite whose files did not make it to disk last time.
        for item in favorites where media.localFile(for: item) == nil {
            Task { await media.preserveFavorite(item) }
        }
    }

    func isFavorite(_ id: String) -> Bool { favoriteIDs.contains(id) }

    /// Returns true when the GIF is now a favorite.
    @discardableResult
    func toggleFavorite(_ item: GIFItem) -> Bool {
        let nowFavorite: Bool
        if favoriteIDs.contains(item.id) {
            favorites.removeAll { $0.id == item.id }
            favoriteIDs.remove(item.id)
            media.releaseFavorite(item)
            nowFavorite = false
        } else {
            favorites.insert(item, at: 0)
            favoriteIDs.insert(item.id)
            let media = self.media
            Task { await media.preserveFavorite(item) }
            nowFavorite = true
        }
        save(favorites, to: favoritesURL)
        onChange?()
        return nowFavorite
    }

    func addRecent(_ item: GIFItem) {
        recents.removeAll { $0.id == item.id }
        recents.insert(item, at: 0)
        if recents.count > Self.maxRecents { recents.removeLast(recents.count - Self.maxRecents) }
        save(recents, to: recentsURL)
        onChange?()
    }

    func clearRecents() {
        recents = []
        save(recents, to: recentsURL)
        onChange?()
    }

    private static func load(_ url: URL) -> [GIFItem] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([GIFItem].self, from: data)) ?? []
    }

    private func save(_ items: [GIFItem], to url: URL) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(items).write(to: url, options: .atomic)
        } catch {
            NSLog("Zing: could not save %@: %@", url.lastPathComponent, error.localizedDescription)
        }
    }
}
