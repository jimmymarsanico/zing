import Foundation
import Testing
@testable import Zing

private func fixture(_ name: String) throws -> Data {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures").appendingPathComponent(name)
    return try Data(contentsOf: url)
}

private func variant(_ size: Int, width: Int = 320, height: Int = 240) -> MediaVariant {
    MediaVariant(url: URL(string: "https://media1.tenor.com/m/abc/x.gif")!, width: width, height: height, size: size)
}

@Suite struct TenorJSONParsing {
    @Test func dropsStaticAndStickerResults() throws {
        let page = try TenorParser.parsePage(json: fixture("search.json"))
        #expect(page.items.count == 6)
        #expect(!page.items.contains { $0.id == "14284264219182206721" }) // flagged static
        #expect(!page.items.contains { $0.id == "8253891576574336116" })  // flagged sticker
        #expect(page.next?.isEmpty == false)
    }

    @Test func mapsFields() throws {
        let item = try #require(TenorParser.parsePage(json: fixture("search.json")).items.first)
        #expect(item.id == "13206845596055018221")
        #expect(item.title == "Ok Nice Grafic")
        #expect(item.pageURL?.absoluteString == "https://tenor.com/view/ok-nice-grafic-gif-13206845596055018221")
        #expect(item.gif.url.host == "media1.tenor.com")
        #expect(item.gif.size == 1_126_771)
        #expect(item.preview.width == 200 && item.preview.height == 150)
        #expect(item.preview.url.pathExtension == "webp")
        #expect(item.sharpPreview != nil && item.mediumGIF != nil)
        #expect(item.filename == "ok-nice-grafic.gif")
    }

    @Test func untitledItemStillGetsAReadableName() throws {
        let item = try #require(TenorParser.parsePage(json: fixture("search.json")).items.last)
        #expect(item.title.isEmpty)
        #expect(item.filename.hasSuffix(".gif") && item.filename.count > 4)
        #expect(!item.displayTitle.isEmpty)
    }

    @Test func rejectsGarbage() {
        #expect(throws: TenorParser.ParseError.notJSON) { try TenorParser.parsePage(json: Data("<html>".utf8)) }
        #expect(throws: TenorParser.ParseError.noResultsArray) {
            try TenorParser.parsePage(json: Data(#"{"error":{"code":400}}"#.utf8))
        }
    }

    @Test func skipsMalformedEntriesWithoutFailing() throws {
        let json = #"""
        {"results":[
          {"id":"1","media_formats":{}},
          {"id":"2","flags":"static,sticker","media_formats":{"gif":{"url":"https://m.tenor.com/a.gif","dims":[1,1],"size":1},"tinywebp":{"url":"https://m.tenor.com/a.webp","dims":[1,1],"size":1}}},
          {"id":"3","media_formats":{"gif":{"url":"javascript:alert(1)","dims":[1,1],"size":1},"tinywebp":{"url":"https://m.tenor.com/a.webp","dims":[1,1],"size":1}}},
          {"id":"4","h1_title":"Fine GIF","media_formats":{"gif":{"url":"https://m.tenor.com/a.gif","dims":[10,5],"size":9},"tinygif":{"url":"https://m.tenor.com/t.gif","dims":[10,5],"size":1}}},
          {"id":"4","h1_title":"Duplicate GIF","media_formats":{"gif":{"url":"https://m.tenor.com/a.gif","dims":[10,5],"size":9},"tinygif":{"url":"https://m.tenor.com/t.gif","dims":[10,5],"size":1}}},
          "nonsense"
        ],"next":""}
        """#
        let page = try TenorParser.parsePage(json: Data(json.utf8))
        #expect(page.items.map(\.id) == ["4"])
        #expect(page.items.first?.title == "Fine")
        #expect(page.next == nil)
    }
}

@Suite struct TenorPageParsing {
    @Test func readsTheEmbeddedKey() throws {
        let html = String(decoding: try fixture("search-page.html"), as: UTF8.self)
        #expect(try TenorParser.apiKey(fromHTML: html) == "FIXTURE-KEY-not-a-real-key")
    }

    @Test func findsResultsByShapeAndFilters() throws {
        let html = String(decoding: try fixture("search-page.html"), as: UTF8.self)
        let page = try TenorParser.parsePage(html: html)
        #expect(page.items.count == 6) // 12 in the fixture; 6 are static or stickers
        #expect(page.next == nil)      // the page route has no paging
        #expect(page.items.allSatisfy { $0.gif.url.pathExtension == "gif" })
    }

    @Test func resultsAreFoundWhateverTheStoreCallsThem() throws {
        let entry = #"{"id":"9","h1_title":"Deep GIF","media_formats":{"gif":{"url":"https://m.tenor.com/a.gif","dims":[4,3],"size":5},"tinywebp":{"url":"https://m.tenor.com/a.webp","dims":[4,3],"size":1}}}"#
        let html = "<html><script id=\"store-cache\" type=\"text/x-cache\">{\"renamed\":{\"deeper\":[{\"x\":{\"results\":[\(entry)]}}]},\"other\":{\"results\":[]}}</script></html>"
        #expect(try TenorParser.parsePage(html: html).items.map(\.id) == ["9"])
    }

    @Test func missingPiecesAreReportedNotCrashed() {
        #expect(throws: TenorParser.ParseError.noDataScript) { try TenorParser.apiKey(fromHTML: "<html></html>") }
        #expect(throws: TenorParser.ParseError.noKey) {
            try TenorParser.apiKey(fromHTML: "<script id=\"data\">bm90IGpzb24=</script>")
        }
        #expect(throws: TenorParser.ParseError.noStoreCache) { try TenorParser.parsePage(html: "<html></html>") }
        #expect(throws: TenorParser.ParseError.noResultsArray) {
            try TenorParser.parsePage(html: "<script id=\"store-cache\">{\"a\":1}</script>")
        }
    }

    @Test func querySlugs() {
        #expect(TenorParser.pageSlug(for: "Thumbs Up") == "thumbs-up")
        #expect(TenorParser.pageSlug(for: "it's 5 o'clock!! 🎉") == "it-s-5-o-clock")
        #expect(TenorParser.pageSlug(for: "?!…") == "")
        #expect(TenorParser.normalizedQuery("  a \n b\t c ") == "a b c")
        #expect(TenorParser.normalizedQuery(String(repeating: "x", count: 999)).count == 120)
    }
}

@Suite struct SizePolicyTests {
    @Test func normalGIFIsUsedAsIs() {
        #expect(SizePolicy.choose(gif: variant(1_300_000), mediumGIF: variant(900_000)).size == 1_300_000)
    }

    @Test func oversizedGIFPicksTheSmallerRendition() {
        #expect(SizePolicy.choose(gif: variant(13_900_000), mediumGIF: variant(6_300_000)).size == 6_300_000)
        #expect(SizePolicy.choose(gif: variant(6_000_000), mediumGIF: variant(9_000_000)).size == 6_000_000)
        #expect(SizePolicy.choose(gif: variant(6_000_000), mediumGIF: nil).size == 6_000_000)
        #expect(SizePolicy.choose(gif: variant(6_000_000), mediumGIF: variant(0)).size == 6_000_000)
    }

    @Test func thresholdIsExclusive() {
        #expect(SizePolicy.choose(gif: variant(5_000_000), mediumGIF: variant(1)).size == 5_000_000)
        #expect(SizePolicy.choose(gif: variant(5_000_001), mediumGIF: variant(1)).size == 1)
    }
}

@Suite struct FilenameTests {
    @Test func slugs() {
        #expect(Filename.make(title: "Mr Bean Thumbs Up GIF", id: "1") == "mr-bean-thumbs-up.gif")
        #expect(Filename.make(title: "Don’t Café", id: "1") == "dont-cafe.gif")
        #expect(Filename.make(title: "GIF", id: "1") == "gif.gif")
        #expect(Filename.make(title: "", tags: ["good", "morning sunshine"], id: "1") == "good-morning-sunshine.gif")
        #expect(Filename.make(title: "🎉", tags: [], id: "42") == "tenor-42.gif")
        #expect(Filename.make(title: "../../.ssh/authorized_keys", id: "1") == "ssh-authorized-keys.gif")
    }

    @Test func lengthIsCappedOnAWordBoundary() {
        let name = Filename.make(title: String(repeating: "wonderful ", count: 30), id: "1")
        #expect(name.count <= Filename.maxLength + 4)
        #expect(!name.contains("--") && !name.hasPrefix("-") && !name.hasSuffix("-.gif"))
        #expect(Filename.make(title: String(repeating: "a", count: 300), id: "1").count == Filename.maxLength + 4)
    }

    @Test func neverOverwrites() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zing-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var names: [String] = []
        for _ in 0..<3 {
            let url = Filename.uniqueURL(for: "thumbs-up.gif", in: dir)
            names.append(url.lastPathComponent)
            try Data("x".utf8).write(to: url)
        }
        #expect(names == ["thumbs-up.gif", "thumbs-up 2.gif", "thumbs-up 3.gif"])
    }

    @Test func cacheIDsCannotEscape() {
        #expect(MediaStore.safeID("../../etc") == "etc")
        #expect(MediaStore.safeID("") == "unknown")
        #expect(MediaStore.safeID("13206845596055018221") == "13206845596055018221")
    }
}

@Suite struct LayoutTests {
    let aspects: [Double] = [1.33, 1, 1.78, 0.8, 1.5, 1.33, 1, 2.4, 0.56, 1.2, 1.33, 1.33, 1, 1.78]

    @Test func fullRowsFillTheWidthAndKeepAspect() {
        let metrics = JustifiedLayout.Metrics()
        let g = JustifiedLayout.compute(sections: [GridSectionSpec(title: nil, aspects: aspects)], width: 720)
        #expect(g.itemFrames[0].count == aspects.count)
        for row in g.rows.dropLast() {
            let frames = row.items.map { g.itemFrames[0][$0] }
            #expect(abs(frames.first!.minX - metrics.insets.width) < 0.01)
            #expect(abs(frames.last!.maxX - (720 - metrics.insets.width)) < 0.5)
            #expect(row.height >= metrics.rowHeight * metrics.minScale - 1)
            #expect(row.height <= metrics.rowHeight * metrics.maxScale + 1)
            for (frame, index) in zip(frames.dropLast(), row.items) {
                #expect(abs(frame.width / frame.height - aspects[index]) < 0.06)
            }
        }
        // No overlaps, rows in order.
        for (a, b) in zip(g.rows, g.rows.dropFirst()) { #expect(a.minY + a.height <= b.minY) }
    }

    @Test func maxRowsAndHiddenPartialRow() {
        let capped = JustifiedLayout.compute(
            sections: [GridSectionSpec(title: "Recents", aspects: aspects, maxRows: 2)], width: 720)
        #expect(capped.rows.count == 2)
        #expect(capped.itemFrames[0].count < aspects.count)
        #expect(capped.headerFrames[0] != nil)

        let open = JustifiedLayout.compute(sections: [GridSectionSpec(title: nil, aspects: aspects)], width: 720)
        let hidden = JustifiedLayout.compute(
            sections: [GridSectionSpec(title: nil, aspects: aspects, hidesIncompleteLastRow: true)], width: 720)
        #expect(hidden.itemFrames[0].count <= open.itemFrames[0].count)
        #expect(hidden.rows.allSatisfy { row in
            abs(hidden.itemFrames[0][row.items.upperBound - 1].maxX - 706) < 0.5
        })
        // A lone partial row is still shown: three results must not vanish.
        let few = JustifiedLayout.compute(
            sections: [GridSectionSpec(title: nil, aspects: [1, 1], hidesIncompleteLastRow: true)], width: 720)
        #expect(few.itemFrames[0].count == 2)
    }

    @Test func emptySectionsTakeNoSpace() {
        let g = JustifiedLayout.compute(sections: [
            GridSectionSpec(title: "Favorites", aspects: []),
            GridSectionSpec(title: "Trending", aspects: [1, 1.5, 1.2, 1.33, 1])
        ], width: 720)
        #expect(g.headerFrames[0] == nil && g.headerFrames[1] != nil)
        #expect(g.first == GridPosition(section: 1, item: 0))
        #expect(JustifiedLayout.compute(sections: [], width: 720).isEmpty)
    }

    @Test func arrowNavigation() {
        let g = JustifiedLayout.compute(sections: [
            GridSectionSpec(title: "A", aspects: [1.33, 1.33, 1.33, 1.33, 1.33, 1.33]),
            GridSectionSpec(title: "B", aspects: aspects)
        ], width: 720)
        let first = GridPosition(section: 0, item: 0)
        #expect(g.horizontalNeighbor(of: first, forward: false) == nil)
        #expect(g.horizontalNeighbor(of: first, forward: true) == GridPosition(section: 0, item: 1))
        #expect(g.verticalNeighbor(of: first, rowDelta: -1, preferredX: 20) == nil)

        // Right from the end of a section crosses into the next one.
        let lastOfA = GridPosition(section: 0, item: 5)
        #expect(g.horizontalNeighbor(of: lastOfA, forward: true) == GridPosition(section: 1, item: 0))
        #expect(g.horizontalNeighbor(of: GridPosition(section: 1, item: 0), forward: false) == lastOfA)

        // Down lands on the item under the same x, and up returns.
        let start = GridPosition(section: 0, item: 1)
        let x = g.frame(at: start)!.midX
        let below = g.verticalNeighbor(of: start, rowDelta: 1, preferredX: x)!
        #expect(g.rowIndex(of: below) == g.rowIndex(of: start)! + 1)
        #expect(g.frame(at: below)!.minX <= x && g.frame(at: below)!.maxX >= x)
        #expect(g.verticalNeighbor(of: below, rowDelta: -1, preferredX: x) == start)

        // Walking right visits every displayed item exactly once.
        var position: GridPosition? = g.first
        var visited = 0
        while let current = position {
            visited += 1
            position = g.horizontalNeighbor(of: current, forward: true)
        }
        #expect(visited == g.itemFrames.reduce(0) { $0 + $1.count })
        #expect(g.verticalNeighbor(of: g.last!, rowDelta: 1, preferredX: 0) == nil)
    }

    @Test func rowLookupByRect() {
        let g = JustifiedLayout.compute(
            sections: [GridSectionSpec(title: nil, aspects: Array(repeating: 1.33, count: 80))], width: 720)
        let visible = g.rows(intersecting: CGRect(x: 0, y: 500, width: 720, height: 400))
        #expect(!visible.isEmpty && visible.count < g.rows.count)
        #expect(visible.allSatisfy { $0.minY + $0.height >= 500 && $0.minY <= 900 })
        #expect(g.rows(intersecting: CGRect(x: 0, y: -500, width: 720, height: 100)).isEmpty)
    }
}

@Suite struct CachePruning {
    @Test func agesOutAndRespectsTheBudgetButNeverTouchesFreshFiles() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("zing-prune-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        let now = Date()
        func entry(_ name: String, hours: Double, bytes: Int) throws {
            let sub = dir.appendingPathComponent(name)
            try fm.createDirectory(at: sub, withIntermediateDirectories: true)
            let file = sub.appendingPathComponent("a.gif")
            try Data(count: bytes).write(to: file)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-hours * 3600)], ofItemAtPath: file.path)
        }
        try entry("eight-days", hours: 192, bytes: 10)
        try entry("two-days", hours: 48, bytes: 4000)
        try entry("five-hours", hours: 5, bytes: 4000)
        try entry("just-copied", hours: 0.1, bytes: 9000)

        MediaStore.prune(directory: dir, now: now, maxBytes: 10_000)
        let left = Set(try fm.contentsOfDirectory(atPath: dir.path))
        #expect(!left.contains("eight-days"))   // older than 7 days
        #expect(!left.contains("two-days"))     // oldest, over budget
        #expect(left.contains("just-copied"))   // protected: used within the hour
    }
}
