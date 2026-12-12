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
        for item in favorites where !media.hasFavoriteFile(for: item) {
            preserve(item)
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
            preserve(item)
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

    private func preserve(_ item: GIFItem) {
        let media = self.media
        Task { [weak self] in
            await media.preserveFavorite(item) { self?.isFavorite(item.id) ?? false }
        }
    }

    /// Loads a list item by item, so one entry a future version cannot read
    /// does not take the rest down with it. A file that cannot be read at all
    /// is set aside as .bak rather than silently overwritten by the next save.
    private static func load(_ url: URL) -> [GIFItem] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        if let items = try? JSONDecoder().decode([GIFItem].self, from: data) { return items }
        if let raw = try? JSONSerialization.jsonObject(with: data) as? [Any] {
            let decoder = JSONDecoder()
            let items = raw.compactMap { entry -> GIFItem? in
                guard let entryData = try? JSONSerialization.data(withJSONObject: entry) else { return nil }
                return try? decoder.decode(GIFItem.self, from: entryData)
            }
            NSLog("Zing: %@ had unreadable entries; kept %d of %d", url.lastPathComponent, items.count, raw.count)
            if !items.isEmpty { return items }
        }
        let backup = url.appendingPathExtension("bak")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.copyItem(at: url, to: backup)
        NSLog("Zing: could not read %@; kept a copy as %@", url.lastPathComponent, backup.lastPathComponent)
        return []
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
