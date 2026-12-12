import Foundation

/// One shared URLSession for everything: HTTP/2 connection reuse across
/// search, previews and downloads, and a disk cache for previews.
enum Net {
    /// tenor.com serves its full page (with the embedded key and results)
    /// only to something that looks like a browser.
    static let browserUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    static let previewCacheBytes = 100 * 1024 * 1024

    static let session: URLSession = {
        let environment = AppEnvironment.current
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 16 * 1024 * 1024,
                                   diskCapacity: previewCacheBytes,
                                   directory: environment.cacheDirectory.appendingPathComponent("http", isDirectory: true))
        config.requestCachePolicy = .useProtocolCachePolicy
        config.httpMaximumConnectionsPerHost = 8
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 15 * 60
        config.waitsForConnectivity = false
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    static let warmHosts = ["tenor.googleapis.com", "media.tenor.com", "media1.tenor.com"]

    private static let warmLock = NSLock()
    private static var lastWarm = Date.distantPast

    /// Opens (or keeps open) connections to the hosts a search will hit, so
    /// the first real request skips DNS + TLS. Cheap HEAD requests, at most
    /// once every 20 seconds.
    static func warmConnections() {
        warmLock.lock()
        let due = Date().timeIntervalSince(lastWarm) > 20
        if due { lastWarm = Date() }
        warmLock.unlock()
        guard due else { return }
        for host in warmHosts {
            guard let url = URL(string: "https://\(host)/") else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "HEAD"
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 5
            session.dataTask(with: request) { _, _, _ in }.resume()
        }
    }

    /// True for failures that mean "no usable network" rather than "the
    /// server said something unexpected".
    static func isConnectivityError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
             .dnsLookupFailed, .timedOut, .dataNotAllowed, .internationalRoamingOff,
             .secureConnectionFailed, .callIsActive:
            return true
        default:
            return false
        }
    }

    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return false
    }
}
