import Foundation

/// Pure parsing of what Tenor sends back: the JSON endpoint's responses, the
/// key embedded in tenor.com pages, and the results embedded in those pages.
/// No networking here, so every function is covered by fixtures.
enum TenorParser {
    enum ParseError: Error, Equatable {
        case notJSON
        case noResultsArray
        case noDataScript
        case noKey
        case noStoreCache
    }

    // MARK: JSON endpoint

    /// Parses a `/v2/search` or `/v2/featured` response body.
    static func parsePage(json data: Data) throws -> GIFPage {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ParseError.notJSON
        }
        guard let rawResults = root["results"] as? [Any] else {
            throw ParseError.noResultsArray
        }
        let results = rawResults.compactMap { $0 as? [String: Any] }
        let next = (root["next"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return GIFPage(items: items(from: results), next: next)
    }

    /// Converts raw result objects, dropping anything Zing must not show:
    /// static single-frame memes, stickers, and entries without usable media.
    static func items(from results: [[String: Any]]) -> [GIFItem] {
        var seen = Set<String>()
        return results.compactMap { raw in
            guard let item = item(from: raw), seen.insert(item.id).inserted else { return nil }
            return item
        }
    }

    static func item(from raw: [String: Any]) -> GIFItem? {
        guard let id = stringID(raw["id"]), !id.isEmpty,
              let formats = raw["media_formats"] as? [String: Any] else { return nil }

        let flags = flagList(raw["flags"])
        if flags.contains("static") || flags.contains("sticker") { return nil }

        guard let gif = variant(formats["gif"]), gif.url.pathExtension.lowercased() == "gif",
              let preview = variant(formats["tinywebp"]) ?? variant(formats["tinygif"]) else {
            return nil
        }

        var title = (raw["h1_title"] as? String) ?? ""
        if title.isEmpty { title = (raw["title"] as? String) ?? "" }
        title = cleanTitle(title)

        return GIFItem(
            id: id,
            title: title,
            description: (raw["content_description"] as? String) ?? "",
            pageURL: (raw["itemurl"] as? String).flatMap(URL.init(string:)),
            tags: (raw["tags"] as? [String]) ?? [],
            preview: preview,
            sharpPreview: variant(formats["webp"]),
            gif: gif,
            mediumGIF: variant(formats["mediumgif"])
        )
    }

    /// "Mr Bean Thumbs Up GIF" → "Mr Bean Thumbs Up".
    static func cleanTitle(_ title: String) -> String {
        var result = title.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in [" GIF", " Gif", " gif"] where result.hasSuffix(suffix) {
            result = String(result.dropLast(suffix.count))
        }
        return result
    }

    private static func stringID(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    /// `flags` is an array on the JSON endpoint; older payloads used a
    /// comma-separated string. Accept both.
    private static func flagList(_ value: Any?) -> Set<String> {
        if let array = value as? [String] { return Set(array.map { $0.lowercased() }) }
        if let string = value as? String {
            return Set(string.lowercased().split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespaces)
            })
        }
        return []
    }

    private static func variant(_ value: Any?) -> MediaVariant? {
        guard let dict = value as? [String: Any],
              let urlString = dict["url"] as? String,
              let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host != nil else { return nil }
        let dims = (dict["dims"] as? [NSNumber])?.map(\.intValue) ?? []
        return MediaVariant(url: url,
                            width: dims.count > 0 ? dims[0] : 0,
                            height: dims.count > 1 ? dims[1] : 0,
                            size: (dict["size"] as? NSNumber)?.intValue ?? 0)
    }

    // MARK: Web page

    /// The API key tenor.com's own page uses, from `<script id="data">`
    /// (base64-encoded JSON, field `API_V2_KEY`).
    static func apiKey(fromHTML html: String) throws -> String {
        guard let encoded = scriptContents(id: "data", in: html) else { throw ParseError.noDataScript }
        let trimmed = encoded.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = Data(base64Encoded: trimmed, options: .ignoreUnknownCharacters),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let key = object["API_V2_KEY"] as? String, !key.isEmpty else {
            throw ParseError.noKey
        }
        return key
    }

    /// Results embedded in a tenor.com page's `<script id="store-cache">`.
    /// The store's key names change with the site, so the results are found
    /// by shape: the object holding a `results` array whose entries carry
    /// `media_formats`. When several match, the one with the most usable GIFs
    /// wins. This path yields one page only.
    static func parsePage(html: String) throws -> GIFPage {
        guard let json = scriptContents(id: "store-cache", in: html),
              let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) else {
            throw ParseError.noStoreCache
        }
        var best: [GIFItem]?
        var stack: [Any] = [root]
        var visited = 0
        while let node = stack.popLast(), visited < 200_000 {
            visited += 1
            if let dict = node as? [String: Any] {
                if let results = (dict["results"] as? [Any])?.compactMap({ $0 as? [String: Any] }),
                   results.contains(where: { $0["media_formats"] != nil }) {
                    let parsed = items(from: results)
                    if parsed.count > (best?.count ?? -1) { best = parsed }
                }
                stack.append(contentsOf: dict.values)
            } else if let array = node as? [Any] {
                stack.append(contentsOf: array)
            }
        }
        guard let best else { throw ParseError.noResultsArray }
        return GIFPage(items: best, next: nil)
    }

    /// Text between `<script id="…" …>` and `</script>`.
    static func scriptContents(id: String, in html: String) -> String? {
        for quote in ["\"", "'"] {
            guard let marker = html.range(of: "<script id=\(quote)\(id)\(quote)"),
                  let open = html.range(of: ">", range: marker.upperBound..<html.endIndex),
                  let close = html.range(of: "</script>", range: open.upperBound..<html.endIndex) else {
                continue
            }
            return String(html[open.upperBound..<close.lowerBound])
        }
        return nil
    }

    // MARK: Query shaping

    /// The JSON endpoint takes queries verbatim. Collapse whitespace and cap
    /// the length so a pasted paragraph cannot produce an absurd URL.
    static func normalizedQuery(_ query: String) -> String {
        let collapsed = query.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return String(collapsed.prefix(120))
    }

    /// tenor.com/search/<slug>-gifs mangles punctuation, so the page path
    /// gets letters and digits only, joined by dashes.
    static func pageSlug(for query: String) -> String {
        var words: [String] = []
        var current = ""
        for character in normalizedQuery(query).lowercased() {
            if character.isLetter || character.isNumber {
                current.append(character)
            } else if !current.isEmpty {
                words.append(current)
                current = ""
            }
        }
        if !current.isEmpty { words.append(current) }
        return words.joined(separator: "-")
    }
}
