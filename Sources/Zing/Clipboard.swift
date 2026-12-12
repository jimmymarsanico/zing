import AppKit
import ImageIO

/// The clipboard contract, in one place.
///
/// A copy puts exactly one item on the pasteboard whose only declared type is
/// `public.file-url`, pointing at a real .gif on disk. No raw GIF data (the
/// system would then also advertise a single-frame `public.tiff`, which is
/// how a paste ends up frozen) and no string or web URL (which is where the
/// stray link comes from).
enum Clipboard {
    /// For diagnostics: whether the last copy needed the plain-item fallback.
    private(set) static var lastCopyUsedFallback = false

    @discardableResult
    static func copyFile(_ url: URL, to pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        if pasteboard.writeObjects([url as NSURL]), pasteboard.pasteboardItems?.count == 1 {
            lastCopyUsedFallback = false
            return true
        }
        lastCopyUsedFallback = true
        // Some restricted contexts refuse NSURL writes; an item carrying only
        // the file URL produces the same pasteboard shape.
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        return pasteboard.writeObjects([item])
    }

    @discardableResult
    static func copyText(_ text: String, to pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    /// Checks a pasteboard against the contract. Returns the violations; an
    /// empty array means the copy is correct.
    static func contractViolations(on pasteboard: NSPasteboard, expecting file: URL) -> [String] {
        var problems: [String] = []
        let items = pasteboard.pasteboardItems ?? []
        if items.count != 1 { problems.append("expected 1 pasteboard item, found \(items.count)") }

        if let item = items.first {
            let declared = item.types.map(\.rawValue)
            if declared != [NSPasteboard.PasteboardType.fileURL.rawValue] {
                problems.append("declared types are \(declared), expected [public.file-url]")
            }
            if let string = item.string(forType: .fileURL), let url = URL(string: string) {
                if !url.isFileURL { problems.append("public.file-url is not a file URL: \(string)") }
                if url.standardizedFileURL.path != file.standardizedFileURL.path {
                    problems.append("file URL points at \(url.path), expected \(file.path)")
                }
            } else {
                problems.append("no readable public.file-url")
            }
        }

        // public.file-url conforms to public.url, so look at content, not
        // type conformance: nothing readable may contain a web link.
        for type in pasteboard.types ?? [] where readableStrings(on: pasteboard, type: type).contains(where: {
            $0.range(of: "http://", options: .caseInsensitive) != nil
                || $0.range(of: "https://", options: .caseInsensitive) != nil
        }) {
            problems.append("type \(type.rawValue) carries a web link")
        }
        let forbidden = ["com.compuserve.gif", "public.tiff", "public.png", "public.utf8-plain-text", "public.html"]
        for type in pasteboard.types ?? [] where forbidden.contains(type.rawValue) {
            problems.append("forbidden type on pasteboard: \(type.rawValue)")
        }

        if !FileManager.default.fileExists(atPath: file.path) {
            problems.append("file does not exist: \(file.path)")
        } else {
            if !MediaStore.looksLikeGIF(file) { problems.append("file does not start with GIF8") }
            let frames = MediaStore.frameCount(of: file)
            if frames < 2 { problems.append("file has \(frames) frame(s); expected an animation") }
        }
        return problems
    }

    /// Every string a paste target could read for `type`. The legacy filename
    /// types are property lists, so those are decoded and walked rather than
    /// scanned as text (an XML plist's DOCTYPE contains an apple.com URL).
    private static func readableStrings(on pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> [String] {
        var strings: [String] = []
        func walk(_ value: Any) {
            if let string = value as? String {
                strings.append(string)
            } else if let array = value as? [Any] {
                array.forEach(walk)
            } else if let dict = value as? [AnyHashable: Any] {
                dict.values.forEach(walk)
            }
        }
        if let data = pasteboard.data(forType: type) {
            if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
               !(plist is String) {
                walk(plist)
                return strings
            }
            strings.append(String(decoding: data.prefix(256 * 1024), as: UTF8.self))
        }
        if let string = pasteboard.string(forType: type) { strings.append(string) }
        return strings
    }

    /// Everything on a pasteboard, so developer tools that must use the real
    /// clipboard can put the user's contents back afterwards.
    struct Saved {
        fileprivate let items: [[(NSPasteboard.PasteboardType, Data)]]
    }

    static func save(_ pasteboard: NSPasteboard = .general) -> Saved {
        Saved(items: (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        })
    }

    static func restore(_ saved: Saved, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        let items = saved.items.filter { !$0.isEmpty }.map { entries -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in entries { item.setData(data, forType: type) }
            return item
        }
        if !items.isEmpty { pasteboard.writeObjects(items) }
    }
}
