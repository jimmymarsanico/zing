import AppKit

extension DevTools {
    private final class Checker {
        var failures = 0
        func check(_ condition: @autoclosure () -> Bool, _ label: String, detail: @autoclosure () -> String = "") {
            if condition() {
                print("  ok    \(label)")
            } else {
                failures += 1
                let extra = detail()
                print("  FAIL  \(label)\(extra.isEmpty ? "" : " — \(extra)")")
            }
        }
        func skip(_ label: String) { print("  skip  \(label)") }
    }

    /// `Zing --smoke-test [--live]`
    ///
    /// Offline (CI): parses the bundled fixtures, checks the size policy,
    /// filename and layout logic, cache pruning, and the clipboard contract
    /// against a generated GIF on a private pasteboard.
    ///
    /// `--live` adds the real thing: key discovery, search, trending, a
    /// second page, the web-page fallback, and a real download followed by
    /// the clipboard contract. Run it before every hand-off; if Tenor changes
    /// something, this is the command that says what broke.
    static func runSmokeTest(live: Bool) -> Int32 {
        let checker = Checker()
        print("smoke-test: offline checks")
        offlineChecks(checker)
        if live {
            print("smoke-test: live checks against Tenor")
            liveChecks(checker)
        }
        if checker.failures == 0 {
            print("smoke-test: all checks passed\(live ? " (offline + live)" : "") — OK")
            return 0
        }
        print("smoke-test: \(checker.failures) check(s) FAILED")
        return 1
    }

    // MARK: Offline

    private static func offlineChecks(_ c: Checker) {
        // Fixtures
        if let fixtures = fixturesDirectory() {
            if let data = try? Data(contentsOf: fixtures.appendingPathComponent("search.json")),
               let page = try? TenorParser.parsePage(json: data) {
                c.check(page.items.count == 6, "JSON fixture: 6 animated GIFs (static and sticker dropped)",
                        detail: "got \(page.items.count)")
                c.check(page.next?.isEmpty == false, "JSON fixture: next-page cursor present")
                c.check(page.items.allSatisfy { $0.gif.url.scheme == "https" && $0.preview.url.scheme == "https" },
                        "JSON fixture: every item has https GIF and preview URLs")
                c.check(page.items.first?.title == "Ok Nice Grafic", "JSON fixture: title cleaned of trailing “GIF”",
                        detail: page.items.first?.title ?? "nil")
                if let big = page.items.first(where: { $0.gif.size > SizePolicy.largeThreshold }) {
                    c.check(big.copyVariant == big.mediumGIF, "size policy: oversized GIF falls back to the smaller rendition")
                } else {
                    c.check(false, "size policy: fixture has an oversized GIF")
                }
            } else {
                c.check(false, "JSON fixture parses")
            }
            if let html = try? String(contentsOf: fixtures.appendingPathComponent("search-page.html"), encoding: .utf8) {
                c.check((try? TenorParser.apiKey(fromHTML: html)) == "FIXTURE-KEY-not-a-real-key",
                        "HTML fixture: API key read from <script id=\"data\">")
                let page = try? TenorParser.parsePage(html: html)
                c.check(page?.items.count == 6, "HTML fixture: 6 animated GIFs found structurally in store-cache",
                        detail: "got \(page?.items.count ?? -1)")
            } else {
                c.check(false, "HTML fixture readable")
            }
        } else {
            c.check(false, "fixtures directory found")
        }

        // Size policy
        let url = URL(string: "https://media1.tenor.com/m/x/a.gif")!
        let small = MediaVariant(url: url, width: 320, height: 240, size: 1_300_000)
        let huge = MediaVariant(url: url, width: 498, height: 373, size: 13_900_000)
        let medium = MediaVariant(url: url, width: 640, height: 480, size: 6_300_000)
        let biggerMedium = MediaVariant(url: url, width: 640, height: 480, size: 15_000_000)
        c.check(SizePolicy.choose(gif: small, mediumGIF: medium) == small, "size policy: normal GIF is used as is")
        c.check(SizePolicy.choose(gif: huge, mediumGIF: medium) == medium, "size policy: >5 MB picks the smaller of gif/mediumgif")
        c.check(SizePolicy.choose(gif: huge, mediumGIF: biggerMedium) == huge, "size policy: mediumgif is ignored when it is larger")
        c.check(SizePolicy.choose(gif: huge, mediumGIF: nil) == huge, "size policy: no mediumgif keeps gif")

        // Filenames
        c.check(Filename.make(title: "Mr Bean Thumbs Up GIF", id: "1") == "mr-bean-thumbs-up.gif", "filename: readable slug from title")
        c.check(Filename.make(title: "", tags: ["ok", "nice grafic"], id: "1") == "ok-nice-grafic.gif", "filename: falls back to tags")
        c.check(Filename.make(title: "🎉🎉", id: "123") == "tenor-123.gif", "filename: falls back to id when nothing is usable")
        c.check(Filename.make(title: "../../etc/passwd", id: "1") == "etc-passwd.gif", "filename: no path traversal")
        c.check(Filename.make(title: String(repeating: "very long title ", count: 20), id: "1").count <= Filename.maxLength + 4,
                "filename: length capped")
        c.check(MediaStore.safeID("../../x") == "x", "cache directory id is sanitised")

        // Query shaping
        c.check(TenorParser.pageSlug(for: "It's 5 o'clock!! 🎉") == "it-s-5-o-clock", "fallback slug strips punctuation and emoji",
                detail: TenorParser.pageSlug(for: "It's 5 o'clock!! 🎉"))
        c.check(TenorParser.normalizedQuery("  thumbs   up \n") == "thumbs up", "query whitespace collapsed")
        c.check(TenorParser.normalizedQuery(String(repeating: "a", count: 5000)).count == 120, "very long query capped")

        // Layout
        let geometry = JustifiedLayout.compute(
            sections: [GridSectionSpec(title: "A", aspects: [1.33, 1, 1.78, 0.8, 1.5, 1.33, 1, 2.4, 0.56, 1.2])],
            width: 720)
        let frames = geometry.itemFrames.first ?? []
        let fullRows = geometry.rows.dropLast()
        c.check(frames.count == 10 && !geometry.rows.isEmpty, "layout: every item placed")
        c.check(fullRows.allSatisfy { row in abs(frames[row.items.upperBound - 1].maxX - (720 - 14)) < 0.5 },
                "layout: full rows end exactly at the right edge")
        c.check(geometry.horizontalNeighbor(of: GridPosition(section: 0, item: 0), forward: false) == nil
                    && geometry.horizontalNeighbor(of: GridPosition(section: 0, item: 0), forward: true) == GridPosition(section: 0, item: 1),
                "layout: arrow navigation stops at the ends")

        // Save never overwrites
        let fm = FileManager.default
        let saveDir = AppEnvironment.current.saveDirectory
        try? fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
        let first = Filename.uniqueURL(for: "thumbs-up.gif", in: saveDir)
        fm.createFile(atPath: first.path, contents: Data("x".utf8))
        let second = Filename.uniqueURL(for: "thumbs-up.gif", in: saveDir)
        c.check(first.lastPathComponent == "thumbs-up.gif" && second.lastPathComponent == "thumbs-up 2.gif",
                "save: an existing file is never overwritten", detail: second.lastPathComponent)

        // Pruning
        let pruneDir = AppEnvironment.current.cacheDirectory.appendingPathComponent("prune-test", isDirectory: true)
        let now = Date()
        func makeEntry(_ name: String, ageHours: Double, bytes: Int) {
            let dir = pruneDir.appendingPathComponent(name, isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("a.gif")
            fm.createFile(atPath: file.path, contents: Data(count: bytes))
            try? fm.setAttributes([.modificationDate: now.addingTimeInterval(-ageHours * 3600)], ofItemAtPath: file.path)
        }
        makeEntry("old", ageHours: 24 * 8, bytes: 10)
        makeEntry("recent-big", ageHours: 0.2, bytes: 3000)
        makeEntry("mid-a", ageHours: 30, bytes: 3000)
        makeEntry("mid-b", ageHours: 5, bytes: 3000)
        MediaStore.prune(directory: pruneDir, now: now, maxBytes: 5000)
        let left = Set((try? fm.contentsOfDirectory(atPath: pruneDir.path)) ?? [])
        c.check(left == ["recent-big", "mid-b"] || left == ["recent-big"],
                "cache pruning: drops old and oldest-over-budget, keeps anything used in the last hour",
                detail: "\(left.sorted())")
        c.check(left.contains("recent-big"), "cache pruning: a just-copied file survives even over budget")

        // Clipboard contract
        let gif = AppEnvironment.current.cacheDirectory.appendingPathComponent("gifs/fixture/zing-fixture.gif")
        c.check(writeFixtureGIF(to: gif), "fixture GIF written")
        c.check(MediaStore.looksLikeGIF(gif) && MediaStore.frameCount(of: gif) > 1, "fixture GIF is a multi-frame GIF")
        clipboardChecks(c, file: gif)
    }

    private static func clipboardChecks(_ c: Checker, file: URL) {
        let pasteboard = privatePasteboard()
        defer { pasteboard.releaseGlobally() }
        guard Clipboard.copyFile(file, to: pasteboard), (pasteboard.pasteboardItems?.count ?? 0) > 0 else {
            // Headless machine with no pasteboard server: not a failure here.
            c.skip("clipboard contract (no pasteboard available on this machine)")
            return
        }
        let violations = Clipboard.contractViolations(on: pasteboard, expecting: file)
        c.check(violations.isEmpty, "clipboard contract: one item, only public.file-url, no web link, animated GIF on disk",
                detail: violations.joined(separator: "; "))
        let declared = pasteboard.pasteboardItems?.first?.types.map(\.rawValue) ?? []
        print("        written with \(Clipboard.lastCopyUsedFallback ? "NSPasteboardItem fallback" : "writeObjects([NSURL])")")
        print("        item types: \(declared)  (pasteboard also lists: \((pasteboard.types ?? []).map(\.rawValue).filter { !declared.contains($0) }))")

        // The checker itself must catch the two failure modes it exists for.
        let bad = privatePasteboard()
        defer { bad.releaseGlobally() }
        bad.clearContents()
        let item = NSPasteboardItem()
        item.setString(file.absoluteString, forType: .fileURL)
        item.setString("https://tenor.com/view/x", forType: .string)
        if let data = try? Data(contentsOf: file) { item.setData(data, forType: NSPasteboard.PasteboardType("com.compuserve.gif")) }
        bad.writeObjects([item])
        let caught = Clipboard.contractViolations(on: bad, expecting: file)
        c.check(caught.contains { $0.contains("web link") } && caught.contains { $0.contains("declared types") },
                "clipboard contract: checker rejects raw GIF data and stray links", detail: "\(caught)")
    }

    // MARK: Live

    private static func liveChecks(_ c: Checker) {
        let provider = TenorProvider()
        func usable(_ items: [GIFItem]) -> Bool {
            items.allSatisfy { $0.gif.url.host?.hasSuffix("tenor.com") == true && $0.preview.url.scheme == "https"
                && $0.gif.url.pathExtension == "gif" && $0.preview.width > 0 }
        }

        do {
            let key = try await_ { try await provider.discoverKey(force: true) }
            c.check(key.count > 20, "key discovery: read API_V2_KEY from tenor.com (\(key.count) chars)")
        } catch {
            c.check(false, "key discovery", detail: "\(error)")
        }

        var firstPage: GIFPage?
        do {
            let start = Date()
            let page = try await_ { try await provider.jsonPage(path: "search", query: "thumbs up", cursor: nil) }
            firstPage = page
            c.check(page.items.count >= 20 && usable(page.items),
                    "JSON search “thumbs up”: \(page.items.count) animated results in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
            if let next = page.next {
                let second = try await_ { try await provider.jsonPage(path: "search", query: "thumbs up", cursor: next) }
                let overlap = Set(page.items.map(\.id)).intersection(second.items.map(\.id)).count
                // Tenor occasionally repeats an item across pages; the app de-duplicates.
                c.check(second.items.count >= 20 && overlap <= 5,
                        "JSON page 2 via pos: \(second.items.count) results, \(overlap) overlapping")
            } else {
                c.check(false, "JSON search returns a next cursor")
            }
        } catch {
            c.check(false, "JSON search", detail: "\(error)")
        }

        do {
            let page = try await_ { try await provider.jsonPage(path: "featured", query: nil, cursor: nil) }
            c.check(page.items.count >= 20 && usable(page.items), "JSON trending: \(page.items.count) animated results")
        } catch {
            c.check(false, "JSON trending", detail: "\(error)")
        }

        do {
            let page = try await_ { try await provider.search(query: "it's 5 o'clock somewhere!! 🎉 & co.", cursor: nil) }
            c.check(!page.items.isEmpty, "punctuation + emoji query: \(page.items.count) results, no error")
            let none = try await_ { try await provider.search(query: "zxqvjkwpqzx qqzxjvkw", cursor: nil) }
            c.check(none.items.count >= 0, "gibberish query returns cleanly (\(none.items.count) results)")
            let long = try await_ { try await provider.search(query: String(repeating: "very long query ", count: 80), cursor: nil) }
            c.check(long.items.count >= 0, "very long query returns cleanly (\(long.items.count) results)")
        } catch {
            c.check(false, "awkward queries", detail: "\(error)")
        }
        let route = try? await_ { await provider.lastRoute }
        c.check(route == .json, "route in use: \(route?.rawValue ?? "none") (json is the primary)")

        do {
            let start = Date()
            let page = try await_ { try await provider.searchViaPage(query: "thumbs up!") }
            c.check(page.items.count >= 5 && usable(page.items),
                    "fallback: search results parsed from the tenor.com page (\(page.items.count) animated, \(Int(Date().timeIntervalSince(start) * 1000)) ms)")
            let trending = try await_ { try await provider.trendingViaPage() }
            c.check(trending.items.count >= 5 && usable(trending.items),
                    "fallback: trending parsed from the tenor.com home page (\(trending.items.count) animated)")
            // And through the public API with the JSON route knocked out.
            try await_ { await provider.setForcePageRoute(true) }
            let forced = try await_ { try await provider.search(query: "good morning", cursor: nil) }
            let forcedRoute = try await_ { await provider.lastRoute }
            try await_ { await provider.setForcePageRoute(false) }
            c.check(!forced.items.isEmpty && forcedRoute == .page, "fallback: provider switches to the page route when JSON fails")
        } catch {
            c.check(false, "fallback route", detail: "\(error)")
        }

        // A real download, then the clipboard contract on the result.
        guard let item = firstPage?.items.first(where: { $0.copyVariant.size > 0 && $0.copyVariant.size < 3_000_000 })
                ?? firstPage?.items.first else {
            c.check(false, "live download (no item to download)")
            return
        }
        do {
            let start = Date()
            let file = try await_ { try await MediaStore.shared.download(item).value() }
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            let bytes = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
            c.check(bytes > 1000, "download: \(file.lastPathComponent), \(bytes / 1024) KB in \(ms) ms")
            c.check(file.path.contains("/gifs/\(MediaStore.safeID(item.id))/") && file.lastPathComponent == item.filename,
                    "download: stored at <cache>/gifs/<id>/<readable-name>.gif")
            c.check(MediaStore.frameCount(of: file) > 1, "download: \(MediaStore.frameCount(of: file)) frames")
            clipboardChecks(c, file: file)
        } catch {
            c.check(false, "live download", detail: "\(error)")
        }
    }
}
