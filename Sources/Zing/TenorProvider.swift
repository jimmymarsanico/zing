import Foundation

/// Everything Zing knows about Tenor lives here and in `TenorParser`.
///
/// There is no registered API key. The primary route is the JSON endpoint
/// tenor.com's own page calls, using the key that page embeds (read at
/// runtime, cached, never hardcoded). If that route fails, the fallback is to
/// fetch the web page itself and read the results embedded in it. Both are
/// undocumented and will break someday; `Zing --smoke-test --live` tells you
/// which one did.
actor TenorProvider: GIFProvider {
    enum Route: String { case json, page }

    nonisolated let displayName = "Tenor"

    private static let endpoint = "https://tenor.googleapis.com/v2"
    private static let mediaFilter = "gif,mediumgif,tinywebp,webp,tinygif"
    private static let pageSize = 50
    private static let keyDefaultsKey = "tenorAPIKey"
    private static let keyDateDefaultsKey = "tenorAPIKeyFetchedAt"
    private static let keyMaxAge: TimeInterval = 24 * 60 * 60

    private let session: URLSession
    private let defaults: UserDefaults
    private var keyTask: Task<String, Error>?
    /// When key discovery last failed or a background refresh last started,
    /// so a tenor.com that stopped embedding the key is not re-fetched on
    /// every query.
    private var lastDiscoveryFailure = Date.distantPast
    private var lastRefreshAttempt = Date.distantPast
    private static let discoveryBackoff: TimeInterval = 60
    private static let refreshBackoff: TimeInterval = 60 * 60

    /// Which route served the most recent successful request.
    private(set) var lastRoute: Route?
    /// Test hook: pretend the JSON endpoint is down.
    private var forcePageRoute = false

    init(session: URLSession = Net.session, defaults: UserDefaults = AppEnvironment.current.defaults) {
        self.session = session
        self.defaults = defaults
    }

    func setForcePageRoute(_ force: Bool) { forcePageRoute = force }

    // MARK: GIFProvider

    func search(query: String, cursor: String?) async throws -> GIFPage {
        let query = TenorParser.normalizedQuery(query)
        guard !query.isEmpty else { return try await trending(cursor: cursor) }
        return try await fetch(
            json: { try await self.jsonPage(path: "search", query: query, cursor: cursor) },
            page: { try await self.searchViaPage(query: query) },
            cursor: cursor)
    }

    func trending(cursor: String?) async throws -> GIFPage {
        try await fetch(
            json: { try await self.jsonPage(path: "featured", query: nil, cursor: cursor) },
            page: { try await self.trendingViaPage() },
            cursor: cursor)
    }

    /// Makes sure a key is cached and reasonably fresh before the first search.
    func prepare() async {
        if cachedKey == nil {
            _ = try? await discoverKey()
        } else if let fetched = defaults.object(forKey: Self.keyDateDefaultsKey) as? Date,
                  Date().timeIntervalSince(fetched) > Self.keyMaxAge,
                  Date().timeIntervalSince(lastRefreshAttempt) > Self.refreshBackoff {
            lastRefreshAttempt = Date()
            _ = try? await discoverKey(force: true)
        }
    }

    // MARK: Routing

    private func fetch(json: () async throws -> GIFPage,
                       page: () async throws -> GIFPage,
                       cursor: String?) async throws -> GIFPage {
        var jsonFailure = "forced"
        var jsonWasConnectivity = false
        if !forcePageRoute {
            do {
                let result = try await json()
                lastRoute = .json
                return result
            } catch {
                if Net.isCancellation(error) { throw CancellationError() }
                // Even a connectivity error falls through: the JSON host
                // being unreachable while tenor.com still works is exactly
                // what the page route is for. If we really are offline, the
                // page route fails the same way a moment later.
                jsonFailure = String(describing: error)
                jsonWasConnectivity = Net.isConnectivityError(error)
                NSLog("Zing: Tenor JSON route failed (%@); trying the page route", jsonFailure)
            }
        }
        // The page route has no cursor: it can only stand in for page one.
        guard cursor == nil else {
            throw jsonWasConnectivity ? ProviderError.offline
                                      : ProviderError.unavailable("json: \(jsonFailure); no paging on page route")
        }
        do {
            let result = try await page()
            lastRoute = .page
            return result
        } catch {
            if Net.isCancellation(error) { throw CancellationError() }
            if Net.isConnectivityError(error) { throw ProviderError.offline }
            throw ProviderError.unavailable("json: \(jsonFailure); page: \(error)")
        }
    }

    // MARK: JSON route

    enum RouteError: Error { case http(Int), keyRejected }

    func jsonPage(path: String, query: String?, cursor: String?) async throws -> GIFPage {
        let key = try await currentKey()
        do {
            return try await requestJSON(path: path, query: query, cursor: cursor, key: key)
        } catch RouteError.keyRejected {
            // The page rotated its key: re-discover once and retry.
            invalidateKey()
            let fresh = try await discoverKey()
            return try await requestJSON(path: path, query: query, cursor: cursor, key: fresh)
        }
    }

    private func requestJSON(path: String, query: String?, cursor: String?, key: String) async throws -> GIFPage {
        var components = URLComponents(string: "\(Self.endpoint)/\(path)")!
        var items = [
            URLQueryItem(name: "key", value: key),
            URLQueryItem(name: "client_key", value: "tenor_web"),
            URLQueryItem(name: "limit", value: String(Self.pageSize)),
            URLQueryItem(name: "contentfilter", value: "low"),
            URLQueryItem(name: "media_filter", value: Self.mediaFilter)
        ]
        if let query { items.insert(URLQueryItem(name: "q", value: query), at: 2) }
        if let cursor { items.append(URLQueryItem(name: "pos", value: cursor)) }
        components.queryItems = items
        // URLComponents leaves "+" alone, which servers read as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw ProviderError.unavailable("bad URL") }

        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // An invalid key comes back as 400 with reason API_KEY_INVALID; a
        // plain 400 (bad parameter) is not a reason to re-discover the key.
        let body = status == 400 ? String(decoding: data.prefix(4096), as: UTF8.self) : ""
        if status == 401 || status == 403 || body.contains("API_KEY_INVALID") || body.contains("API key") {
            throw RouteError.keyRejected
        }
        guard status == 200 else { throw RouteError.http(status) }
        return try TenorParser.parsePage(json: data)
    }

    // MARK: Key discovery

    private var cachedKey: String? {
        guard let key = defaults.string(forKey: Self.keyDefaultsKey), !key.isEmpty else { return nil }
        return key
    }

    private func invalidateKey() {
        defaults.removeObject(forKey: Self.keyDefaultsKey)
        defaults.removeObject(forKey: Self.keyDateDefaultsKey)
    }

    private func currentKey() async throws -> String {
        if let key = cachedKey {
            if let fetched = defaults.object(forKey: Self.keyDateDefaultsKey) as? Date,
               Date().timeIntervalSince(fetched) > Self.keyMaxAge, keyTask == nil,
               Date().timeIntervalSince(lastRefreshAttempt) > Self.refreshBackoff {
                // Stale but probably still valid: use it now, refresh behind.
                lastRefreshAttempt = Date()
                Task { _ = try? await self.discoverKey(force: true) }
            }
            return key
        }
        return try await discoverKey()
    }

    /// Reads the key from tenor.com. Concurrent callers share one request.
    @discardableResult
    func discoverKey(force: Bool = false) async throws -> String {
        if let keyTask { return try await keyTask.value }
        if !force, Date().timeIntervalSince(lastDiscoveryFailure) < Self.discoveryBackoff {
            throw ProviderError.unavailable("key discovery failed recently; backing off")
        }
        let session = self.session
        let task = Task<String, Error> {
            let html = try await Self.fetchHTML("https://tenor.com/", session: session)
            return try TenorParser.apiKey(fromHTML: html)
        }
        keyTask = task
        defer { keyTask = nil }
        let key: String
        do {
            key = try await task.value
        } catch {
            if !Net.isCancellation(error), !Net.isConnectivityError(error) { lastDiscoveryFailure = Date() }
            throw error
        }
        defaults.set(key, forKey: Self.keyDefaultsKey)
        defaults.set(Date(), forKey: Self.keyDateDefaultsKey)
        return key
    }

    // MARK: Page route

    func searchViaPage(query: String) async throws -> GIFPage {
        let slug = TenorParser.pageSlug(for: query)
        guard !slug.isEmpty else { return GIFPage(items: [], next: nil) }
        let encoded = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug
        let html = try await Self.fetchHTML("https://tenor.com/search/\(encoded)-gifs", session: session)
        return try TenorParser.parsePage(html: html)
    }

    func trendingViaPage() async throws -> GIFPage {
        let html = try await Self.fetchHTML("https://tenor.com/", session: session)
        return try TenorParser.parsePage(html: html)
    }

    private static func fetchHTML(_ urlString: String, session: URLSession) async throws -> String {
        guard let url = URL(string: urlString) else { throw ProviderError.unavailable("bad URL") }
        var request = URLRequest(url: url)
        request.setValue(Net.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // Let the parser decide about a 404: if the page still embeds a
        // store, its (possibly empty) results are the answer.
        guard status == 200 || status == 404 else { throw RouteError.http(status) }
        return String(decoding: data, as: UTF8.self)
    }
}
