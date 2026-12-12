import Foundation
import QuartzCore

/// Lightweight timing instrumentation for the three things that have to feel
/// instant: summon → panel shown, last keystroke → results → first preview,
/// and Return → GIF on the clipboard.
///
/// Always measured (it is a handful of timestamps); printed when the app is
/// launched with `--timings`, and collected by the `Zing --timings` tool.
final class Timings {
    static let shared = Timings()

    struct Sample {
        let name: String
        let milliseconds: Double
        let note: String
    }

    var isLoggingEnabled = false
    /// Receives every sample (the `--timings` tool collects them here).
    var onSample: ((Sample) -> Void)?
    private(set) var last: [String: Double] = [:]

    private var queryStart: CFTimeInterval?
    private var awaitingFirstPreview = false
    private var queryText = ""

    func record(_ name: String, since start: CFTimeInterval, note: String = "") {
        record(name, milliseconds: (CACurrentMediaTime() - start) * 1000, note: note)
    }

    func record(_ name: String, milliseconds: Double, note: String = "") {
        last[name] = milliseconds
        let sample = Sample(name: name, milliseconds: milliseconds, note: note)
        onSample?(sample)
        if isLoggingEnabled {
            let suffix = note.isEmpty ? "" : "  (\(note))"
            print(String(format: "timing: %@ %.1f ms%@", name, milliseconds, suffix))
            fflush(stdout)
        }
    }

    // MARK: Query flow

    func queryChanged(_ text: String) {
        queryStart = CACurrentMediaTime()
        queryText = text
        awaitingFirstPreview = false
    }

    func cancelQuery() {
        queryStart = nil
        awaitingFirstPreview = false
    }

    func resultsArrived(count: Int, cached: Bool) {
        guard let queryStart else { return }
        record(cached ? "query-to-results-cached" : "query-to-results", since: queryStart,
               note: "\(count) results for “\(queryText)”")
        awaitingFirstPreview = count > 0
        if count == 0 { self.queryStart = nil }
    }

    /// Called whenever a preview shows its first frame.
    func previewDisplayed() {
        guard awaitingFirstPreview, let queryStart else { return }
        awaitingFirstPreview = false
        record("query-to-first-preview", since: queryStart, note: "“\(queryText)”")
        self.queryStart = nil
    }
}
