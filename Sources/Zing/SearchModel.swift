import Foundation

/// Search state: the current query, its results, trending, paging, and the
/// in-memory cache that makes a repeated query instant. Main thread only.
final class SearchModel {
    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(ProviderError)
    }

    static let debounce: TimeInterval = 0.16
    private static let cacheLifetime: TimeInterval = 10 * 60
    private static let cacheLimit = 60

    let provider: GIFProvider
    /// Called on the main thread after any state change.
    var onChange: (() -> Void)?

    /// What the user has typed (normalized).
    private(set) var query = ""
    /// The query `results` belong to. While a new query loads this lags
    /// behind `query`, and the panel shows the old results dimmed.
    private(set) var resultsQuery = ""
    private(set) var results: [GIFItem] = []
    private(set) var resultsNext: String?
    private(set) var phase: Phase = .idle

    private(set) var trending: [GIFItem] = []
    private(set) var trendingNext: String?
    private(set) var trendingPhase: Phase = .idle
    private var trendingLoadedAt = Date.distantPast

    private(set) var isLoadingMore = false

    private struct CacheEntry {
        var items: [GIFItem]
        var next: String?
        var storedAt: Date
    }
    private var cache: [String: CacheEntry] = [:]
    private var searchTask: Task<Void, Never>?
    private var moreTask: Task<Void, Never>?
    private var trendingTask: Task<Void, Never>?
    /// Bumped on every query change; results from older generations are dropped.
    private var generation = 0

    init(provider: GIFProvider) {
        self.provider = provider
    }

    var isSearching: Bool { !query.isEmpty }
    /// True while the grid is showing results for something other than `query`.
    var resultsAreStale: Bool { isSearching && (phase == .loading) && resultsQuery != query }

    // MARK: Query

    func setQuery(_ text: String) {
        let normalized = TenorParser.normalizedQuery(text)
        guard normalized != query else { return }
        query = normalized
        generation += 1
        searchTask?.cancel()
        moreTask?.cancel()
        isLoadingMore = false

        if normalized.isEmpty {
            phase = .idle
            results = []
            resultsNext = nil
            resultsQuery = ""
            Timings.shared.cancelQuery()
            onChange?()
            return
        }

        Timings.shared.queryChanged(normalized)
        if let entry = cache[normalized.lowercased()], Date().timeIntervalSince(entry.storedAt) < Self.cacheLifetime {
            apply(items: entry.items, next: entry.next, for: normalized, cached: true)
            return
        }

        phase = .loading
        onChange?()
        startSearch(normalized, delay: Self.debounce)
    }

    /// Re-runs the current query (or trending) after a failure.
    func retry() {
        if isSearching {
            generation += 1
            phase = .loading
            onChange?()
            startSearch(query, delay: 0)
        } else {
            loadTrending(force: true)
        }
    }

    private func startSearch(_ text: String, delay: TimeInterval) {
        let generation = self.generation
        let provider = self.provider
        searchTask = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            do {
                let page = try await provider.search(query: text, cursor: nil)
                guard let self, !Task.isCancelled, self.generation == generation else { return }
                self.apply(items: page.items, next: page.next, for: text, cached: false)
            } catch {
                guard let self, !Task.isCancelled, self.generation == generation,
                      !Net.isCancellation(error) else { return }
                self.phase = .failed((error as? ProviderError) ?? .unavailable(String(describing: error)))
                self.results = []
                self.resultsNext = nil
                self.resultsQuery = text
                self.onChange?()
            }
        }
    }

    private func apply(items: [GIFItem], next: String?, for text: String, cached: Bool) {
        results = items
        resultsNext = items.isEmpty ? nil : next
        resultsQuery = text
        phase = .loaded
        if !cached { store(text) } // a cache hit must not renew its own lifetime
        Timings.shared.resultsArrived(count: items.count, cached: cached)
        onChange?()
    }

    private func store(_ text: String) {
        cache[text.lowercased()] = CacheEntry(items: results, next: resultsNext, storedAt: Date())
        if cache.count > Self.cacheLimit, let oldest = cache.min(by: { $0.value.storedAt < $1.value.storedAt }) {
            cache[oldest.key] = nil
        }
    }

    // MARK: Paging

    /// Loads the next page of whatever is showing. Called as the selection or
    /// the scroll position nears the end; a no-op when nothing more exists.
    func loadMore() {
        guard !isLoadingMore else { return }
        if isSearching {
            guard phase == .loaded, resultsQuery == query, let cursor = resultsNext else { return }
            let text = query
            let generation = self.generation
            isLoadingMore = true
            let provider = self.provider
            moreTask = Task { @MainActor [weak self] in
                let page = try? await provider.search(query: text, cursor: cursor)
                guard let self, self.generation == generation, !Task.isCancelled else { return }
                self.isLoadingMore = false
                guard let page else {
                    // A failed page keeps the cursor: the next nudge retries.
                    self.onChange?()
                    return
                }
                let known = Set(self.results.map(\.id))
                let fresh = page.items.filter { !known.contains($0.id) }
                self.results += fresh
                self.resultsNext = fresh.isEmpty ? nil : page.next
                self.cache[text.lowercased()]?.items = self.results
                self.cache[text.lowercased()]?.next = self.resultsNext
                self.onChange?()
            }
        } else {
            guard trendingPhase == .loaded, let cursor = trendingNext else { return }
            isLoadingMore = true
            let provider = self.provider
            moreTask = Task { @MainActor [weak self] in
                let page = try? await provider.trending(cursor: cursor)
                guard let self, !Task.isCancelled else { return }
                self.isLoadingMore = false
                if let page {
                    let known = Set(self.trending.map(\.id))
                    let fresh = page.items.filter { !known.contains($0.id) }
                    self.trending += fresh
                    self.trendingNext = fresh.isEmpty ? nil : page.next
                }
                if !self.isSearching { self.onChange?() }
            }
        }
    }

    // MARK: Trending

    /// Loads trending if it has never loaded, failed, or is over 15 minutes old.
    func loadTrending(force: Bool = false) {
        let age = Date().timeIntervalSince(trendingLoadedAt)
        let needed: Bool
        switch trendingPhase {
        case .loading: needed = false
        case .loaded: needed = force || age > 15 * 60
        case .idle, .failed: needed = true
        }
        guard needed else { return }
        if trending.isEmpty { trendingPhase = .loading }
        onChange?()
        let provider = self.provider
        trendingTask?.cancel()
        trendingTask = Task { @MainActor [weak self] in
            do {
                let page = try await provider.trending(cursor: nil)
                guard let self, !Task.isCancelled else { return }
                self.trending = page.items
                self.trendingNext = page.items.isEmpty ? nil : page.next
                self.trendingPhase = .loaded
                self.trendingLoadedAt = Date()
                self.onChange?()
            } catch {
                guard let self, !Task.isCancelled, !Net.isCancellation(error) else { return }
                // Keep showing an older trending list if there is one.
                if self.trending.isEmpty {
                    self.trendingPhase = .failed((error as? ProviderError) ?? .unavailable(String(describing: error)))
                } else {
                    self.trendingPhase = .loaded
                }
                self.onChange?()
            }
        }
    }
}
