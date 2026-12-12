import Foundation

/// One downloadable rendition of a GIF (a preview, the full GIF, …).
struct MediaVariant: Codable, Hashable {
    let url: URL
    let width: Int
    let height: Int
    /// Size in bytes as reported by the provider; 0 when unknown.
    let size: Int
}

/// A provider-independent GIF. Everything the UI, the library and the
/// clipboard need; nothing here knows about Tenor.
struct GIFItem: Codable, Hashable, Identifiable {
    let id: String
    /// Short human title, e.g. "Mr Bean Thumbs Up". May be empty.
    let title: String
    /// Longer description (used for tooltips and accessibility).
    let description: String
    /// The provider's web page for this GIF ("Copy link").
    let pageURL: URL?
    let tags: [String]

    /// Small animated preview shown in the grid first.
    let preview: MediaVariant
    /// Sharper animated preview that replaces `preview` once the grid settles.
    let sharpPreview: MediaVariant?
    /// The full-quality GIF.
    let gif: MediaVariant
    /// An alternative full GIF rendition, not reliably smaller.
    let mediumGIF: MediaVariant?

    /// Width over height, clamped so one extreme GIF cannot wreck a row.
    var aspectRatio: Double {
        guard preview.width > 0, preview.height > 0 else { return 4.0 / 3.0 }
        return min(max(Double(preview.width) / Double(preview.height), 0.56), 2.4)
    }

    /// The rendition that goes on the clipboard. See `SizePolicy`.
    var copyVariant: MediaVariant { SizePolicy.choose(gif: gif, mediumGIF: mediumGIF) }

    /// Readable filename for the copied or saved file.
    var filename: String { Filename.make(title: title, tags: tags, id: id) }

    var displayTitle: String {
        if !title.isEmpty { return title }
        if !description.isEmpty { return description }
        return "GIF"
    }
}

/// One page of results plus the cursor for the next page (nil at the end).
struct GIFPage {
    var items: [GIFItem]
    var next: String?
}

/// Full GIFs can be huge (13.9 MB seen on a single results page) and the
/// "medium" rendition is not reliably smaller, so choose by reported size.
enum SizePolicy {
    static let largeThreshold = 5_000_000

    static func choose(gif: MediaVariant, mediumGIF: MediaVariant?) -> MediaVariant {
        guard gif.size > largeThreshold,
              let mediumGIF, mediumGIF.size > 0, mediumGIF.size < gif.size else { return gif }
        return mediumGIF
    }
}

enum Filename {
    static let maxLength = 60

    /// "Mr Bean Thumbs Up GIF" → "mr-bean-thumbs-up.gif". Falls back to the
    /// tags and then to the id, and never returns an empty or hidden name.
    static func make(title: String, tags: [String] = [], id: String) -> String {
        var slug = slugify(title)
        if slug.isEmpty { slug = slugify(tags.prefix(3).joined(separator: " ")) }
        if slug.isEmpty { slug = "tenor-" + slugify(id) }
        if slug == "tenor-" { slug = "gif" }
        return slug + ".gif"
    }

    static func slugify(_ text: String) -> String {
        // Fold accents ("café" → "cafe") and drop anything that is not a
        // letter or digit, emoji included.
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        var words: [String] = []
        var current = ""
        for scalar in folded.unicodeScalars {
            let isASCIIAlphanumeric = scalar.isASCII
                && (CharacterSet.alphanumerics.contains(scalar))
            if isASCIIAlphanumeric {
                current.unicodeScalars.append(scalar)
            } else if scalar == "'" || scalar == "\u{2019}" {
                continue // "don't" → "dont", not "don-t"
            } else if !current.isEmpty {
                words.append(current)
                current = ""
            }
        }
        if !current.isEmpty { words.append(current) }
        // Tenor titles end in "GIF"; "thumbs-up-gif.gif" reads badly.
        while let last = words.last, ["gif", "gifs"].contains(last), words.count > 1 { words.removeLast() }

        var slug = ""
        for word in words {
            let candidate = slug.isEmpty ? word : slug + "-" + word
            if candidate.count > maxLength { break }
            slug = candidate
        }
        if slug.isEmpty, let first = words.first { slug = String(first.prefix(maxLength)) }
        return slug
    }

    /// A destination in `directory` that does not exist yet:
    /// "name.gif", then "name 2.gif", "name 3.gif", …
    static func uniqueURL(for filename: String, in directory: URL,
                          fileManager: FileManager = .default) -> URL {
        let base = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        var candidate = directory.appendingPathComponent(filename)
        var counter = 2
        while fileManager.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            candidate = directory.appendingPathComponent(name)
            counter += 1
        }
        return candidate
    }
}
