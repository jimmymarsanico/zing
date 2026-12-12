import AppKit
import ImageIO

/// A full-GIF download in progress or finished. Main-thread only. The panel
/// starts one as a prefetch when the selection settles, and a copy/save joins
/// the same download instead of starting another.
final class GIFDownload {
    enum State {
        case running(fraction: Double)
        case finished(URL)
        case failed(Error)
    }

    let item: GIFItem
    private(set) var state: State = .running(fraction: 0)
    /// True once something (copy, save, favorite) needs the result, so that a
    /// moving selection no longer cancels it.
    private(set) var claims = 0
    var isClaimed: Bool { claims > 0 }

    /// Each waiter (copy, save, favorite) claims the download and releases it
    /// if it stops caring; one giving up never cancels it for another.
    func claim() { claims += 1 }
    func releaseClaim() { claims = max(claims - 1, 0) }

    fileprivate var task: URLSessionDownloadTask?
    fileprivate var progressObservation: NSKeyValueObservation?
    private var observers: [UUID: (GIFDownload) -> Void] = [:]

    fileprivate init(item: GIFItem) { self.item = item }

    var fraction: Double {
        switch state {
        case .running(let fraction): return fraction
        case .finished: return 1
        case .failed: return 0
        }
    }

    var isRunning: Bool {
        if case .running = state { return true }
        return false
    }

    /// Calls `handler` on every progress change and once on completion.
    @discardableResult
    func observe(_ handler: @escaping (GIFDownload) -> Void) -> UUID {
        let token = UUID()
        observers[token] = handler
        return token
    }

    func removeObserver(_ token: UUID?) {
        if let token { observers[token] = nil }
    }

    /// Awaits the finished file.
    @MainActor
    func value() async throws -> URL {
        switch state {
        case .finished(let url): return url
        case .failed(let error): throw error
        case .running: break
        }
        return try await withCheckedThrowingContinuation { continuation in
            var token: UUID?
            token = observe { [weak self] download in
                switch download.state {
                case .running: return
                case .finished(let url): continuation.resume(returning: url)
                case .failed(let error): continuation.resume(throwing: error)
                }
                self?.removeObserver(token)
            }
        }
    }

    fileprivate func update(_ newState: State) {
        guard isRunning else { return } // finished and failed are final
        state = newState
        for handler in Array(observers.values) { handler(self) }
        if !isRunning {
            observers.removeAll()
            progressObservation = nil
            task = nil
        }
    }
}

enum MediaError: Error {
    case http(Int)
    case notAGIF
    case cancelled
}

/// Files on disk: the prunable cache of copied GIFs, and the favorites folder
/// that is never pruned. Also loads preview data (memory → disk cache → net).
final class MediaStore {
    static let shared = MediaStore()

    /// Cache bounds: 7 days or 100 MB of GIFs, whichever comes first (the
    /// HTTP preview cache is capped separately at another 100 MB).
    static let maxAge: TimeInterval = 7 * 24 * 60 * 60
    static let maxBytes = 100 * 1024 * 1024
    /// A copied file must outlive the paste: never prune anything this fresh.
    static let protectedAge: TimeInterval = 60 * 60

    let gifDirectory: URL
    let favoritesDirectory: URL

    private let session: URLSession
    private let fileManager = FileManager.default
    private var downloads: [String: GIFDownload] = [:]
    private let previewCache: NSCache<NSURL, NSData> = {
        let cache = NSCache<NSURL, NSData>()
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()

    init(environment: AppEnvironment = .current, session: URLSession = Net.session) {
        gifDirectory = environment.cacheDirectory.appendingPathComponent("gifs", isDirectory: true)
        favoritesDirectory = environment.supportDirectory.appendingPathComponent("Favorites", isDirectory: true)
        self.session = session
    }

    // MARK: Paths

    private func cacheURL(for item: GIFItem) -> URL {
        gifDirectory.appendingPathComponent(Self.safeID(item.id), isDirectory: true)
            .appendingPathComponent(item.filename)
    }

    func favoriteDirectory(for id: String) -> URL {
        favoritesDirectory.appendingPathComponent(Self.safeID(id), isDirectory: true)
    }

    private func favoriteGIFURL(for item: GIFItem) -> URL {
        favoriteDirectory(for: item.id).appendingPathComponent(item.filename)
    }

    private func favoritePreviewURL(for id: String) -> URL {
        favoriteDirectory(for: id).appendingPathComponent("preview.webp")
    }

    /// Ids come from the network; keep them from escaping the directory.
    static func safeID(_ id: String) -> String {
        let cleaned = String(id.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_"
        }.prefix(80))
        return cleaned.isEmpty ? "unknown" : cleaned
    }

    /// The full GIF if it is already on disk (favorites first, then cache).
    func localFile(for item: GIFItem) -> URL? {
        for url in [favoriteGIFURL(for: item), cacheURL(for: item)]
        where fileManager.fileExists(atPath: url.path) {
            return url
        }
        return nil
    }

    // MARK: Full GIF downloads

    func existingDownload(for item: GIFItem) -> GIFDownload? { downloads[item.id] }

    /// Starts (or joins) the download of the full GIF. Main thread only.
    func download(_ item: GIFItem) -> GIFDownload {
        dispatchPrecondition(condition: .onQueue(.main))
        if let existing = downloads[item.id] { return existing }

        let download = GIFDownload(item: item)
        if let local = localFile(for: item) {
            download.update(.finished(local))
            return download
        }
        downloads[item.id] = download

        let variant = item.copyVariant
        let destination = cacheURL(for: item)
        let expectedBytes = Int64(variant.size)
        var request = URLRequest(url: variant.url)
        request.cachePolicy = .reloadIgnoringLocalCacheData // we keep our own file
        request.timeoutInterval = 30

        let task = session.downloadTask(with: request) { [weak self, weak download] temp, response, error in
            // Runs on the session's delegate queue; the temp file dies when
            // this closure returns, so move it now.
            let result = Result<URL, Error> {
                if let error { throw error }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else { throw MediaError.http(status) }
                guard let temp else { throw MediaError.notAGIF }
                guard Self.looksLikeGIF(temp) else { throw MediaError.notAGIF }
                let fm = FileManager.default
                try fm.createDirectory(at: destination.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
                try? fm.removeItem(at: destination)
                try fm.moveItem(at: temp, to: destination)
                return destination
            }
            DispatchQueue.main.async {
                guard let self, let download else { return }
                if self.downloads[download.item.id] === download { self.downloads[download.item.id] = nil }
                switch result {
                case .success(let url): download.update(.finished(url))
                case .failure(let error): download.update(.failed(error))
                }
            }
        }
        task.priority = URLSessionTask.highPriority
        download.task = task
        download.progressObservation = task.observe(\.countOfBytesReceived) { [weak download] task, _ in
            let expected = task.countOfBytesExpectedToReceive > 0 ? task.countOfBytesExpectedToReceive : expectedBytes
            guard expected > 0 else { return }
            let fraction = min(Double(task.countOfBytesReceived) / Double(expected), 0.99)
            DispatchQueue.main.async { download?.update(.running(fraction: fraction)) }
        }
        task.resume()
        return download
    }

    /// Cancels a prefetch nobody is waiting on. Downloads that are mostly
    /// done are allowed to finish: the bytes are already paid for.
    func cancelIfUnclaimed(_ download: GIFDownload?) {
        guard let download, download.isRunning, !download.isClaimed, download.fraction < 0.5 else { return }
        cancel(download)
    }

    func cancel(_ download: GIFDownload) {
        guard download.isRunning else { return }
        if downloads[download.item.id] === download { downloads[download.item.id] = nil }
        download.task?.cancel()
        download.update(.failed(MediaError.cancelled))
    }

    static func looksLikeGIF(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let header = (try? handle.read(upToCount: 4)) ?? Data()
        return header == Data("GIF8".utf8)
    }

    static func frameCount(of url: URL) -> Int {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return 0 }
        return CGImageSourceGetCount(source)
    }

    /// True when the favorite's own copy of the GIF is on disk.
    func hasFavoriteFile(for item: GIFItem) -> Bool {
        fileManager.fileExists(atPath: favoriteGIFURL(for: item).path)
    }

    /// The file to put on the clipboard. Always a path inside the cache, so
    /// un-favoriting a GIF a moment after copying it cannot pull the file
    /// out from under the paste.
    func clipboardFile(for item: GIFItem, source: URL) -> URL {
        let cached = cacheURL(for: item)
        if source.standardizedFileURL == cached.standardizedFileURL { return source }
        if !fileManager.fileExists(atPath: cached.path) {
            try? fileManager.createDirectory(at: cached.deletingLastPathComponent(), withIntermediateDirectories: true)
            do {
                try fileManager.linkItem(at: source, to: cached)
            } catch {
                guard (try? fileManager.copyItem(at: source, to: cached)) != nil else { return source }
            }
        }
        return cached
    }

    /// Marks a file as just used so pruning leaves it alone.
    func touch(_ url: URL) {
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        try? fileManager.setAttributes([.modificationDate: Date()],
                                       ofItemAtPath: url.deletingLastPathComponent().path)
    }

    // MARK: Previews

    /// Encoded preview bytes for a grid cell. Favorites are read from their
    /// local copy so they keep working if the provider drops the GIF.
    func previewData(for variant: MediaVariant, itemID: String) async throws -> Data {
        let key = variant.url as NSURL
        if let cached = previewCache.object(forKey: key) { return cached as Data }

        let local = favoritePreviewURL(for: itemID)
        let request = URLRequest(url: variant.url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 20)
        let data: Data
        do {
            let (body, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, !body.isEmpty else { throw MediaError.http(status) }
            data = body
        } catch {
            if Net.isCancellation(error) { throw error }
            guard let saved = try? Data(contentsOf: local), !saved.isEmpty else { throw error }
            data = saved
        }
        previewCache.setObject(data as NSData, forKey: key, cost: data.count)
        return data
    }

    func cachedPreviewData(for variant: MediaVariant) -> Data? {
        previewCache.object(forKey: variant.url as NSURL) as Data?
    }

    // MARK: Favorites

    /// Copies the GIF and its preview into the favorites folder, downloading
    /// whatever is missing. Safe to call repeatedly.
    func preserveFavorite(_ item: GIFItem, stillWanted: @escaping @MainActor () -> Bool) async {
        let directory = favoriteDirectory(for: item.id)
        defer {
            // Toggled back off while we were working: leave nothing behind.
            Task { @MainActor in
                if !stillWanted() { try? FileManager.default.removeItem(at: directory) }
            }
        }
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        let previewURL = favoritePreviewURL(for: item.id)
        if !fileManager.fileExists(atPath: previewURL.path),
           let data = try? await previewData(for: item.preview, itemID: item.id) {
            try? data.write(to: previewURL, options: .atomic)
        }

        let gifURL = favoriteGIFURL(for: item)
        guard !fileManager.fileExists(atPath: gifURL.path) else { return }
        let download = await MainActor.run { () -> GIFDownload in
            let download = self.download(item)
            download.claim()
            return download
        }
        guard let source = try? await download.value(), await stillWanted() else { return }
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        if source != gifURL, !fileManager.fileExists(atPath: gifURL.path) {
            try? fileManager.copyItem(at: source, to: gifURL)
        }
    }

    /// Removes a favorite's files. The GIF moves back into the prunable cache
    /// rather than vanishing, in case it was copied a moment ago and has not
    /// been pasted yet.
    func releaseFavorite(_ item: GIFItem) {
        let gifURL = favoriteGIFURL(for: item)
        let cached = cacheURL(for: item)
        if fileManager.fileExists(atPath: gifURL.path), !fileManager.fileExists(atPath: cached.path) {
            try? fileManager.createDirectory(at: cached.deletingLastPathComponent(),
                                             withIntermediateDirectories: true)
            try? fileManager.moveItem(at: gifURL, to: cached)
            touch(cached)
        }
        try? fileManager.removeItem(at: favoriteDirectory(for: item.id))
    }

    // MARK: Pruning

    /// Deletes cached GIFs older than `maxAge`, then the oldest beyond
    /// `maxBytes`. Anything used in the last hour is always kept. Runs on a
    /// background queue.
    func pruneCache(now: Date = Date()) {
        let directory = gifDirectory
        DispatchQueue.global(qos: .utility).async {
            Self.prune(directory: directory, now: now)
        }
    }

    @discardableResult
    static func prune(directory: URL, now: Date = Date(), maxAge: TimeInterval = MediaStore.maxAge,
                      maxBytes: Int = MediaStore.maxBytes,
                      protectedAge: TimeInterval = MediaStore.protectedAge) -> Int {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return 0
        }
        struct Entry { let url: URL; let modified: Date; let bytes: Int }
        var kept: [Entry] = []
        var removed = 0
        for entry in entries {
            var bytes = 0
            var modified = Date.distantPast
            let files = (try? fm.contentsOfDirectory(
                at: entry, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])) ?? []
            for file in files {
                let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                bytes += values?.fileSize ?? 0
                modified = max(modified, values?.contentModificationDate ?? .distantPast)
            }
            if files.isEmpty {
                modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast
            }
            let age = now.timeIntervalSince(modified)
            if age > maxAge && age > protectedAge {
                try? fm.removeItem(at: entry)
                removed += 1
            } else {
                kept.append(Entry(url: entry, modified: modified, bytes: bytes))
            }
        }
        var total = kept.reduce(0) { $0 + $1.bytes }
        for entry in kept.sorted(by: { $0.modified < $1.modified }) where total > maxBytes {
            guard now.timeIntervalSince(entry.modified) > protectedAge else { continue }
            try? fm.removeItem(at: entry.url)
            total -= entry.bytes
            removed += 1
        }
        return removed
    }
}
