import Foundation

/// The seam between Zing and wherever GIFs come from. Tenor is the only
/// implementation in 1.0; Giphy, Klipy and GetYarn would be further ones.
protocol GIFProvider: AnyObject, Sendable {
    /// Shown in the footer ("via Tenor").
    var displayName: String { get }
    /// `cursor` is nil for the first page, or `GIFPage.next` from the last one.
    func search(query: String, cursor: String?) async throws -> GIFPage
    func trending(cursor: String?) async throws -> GIFPage
    /// Optional cheap preparation when the panel opens.
    func prepare() async
}

extension GIFProvider {
    func prepare() async {}
}

enum ProviderError: Error, Equatable {
    /// No usable network.
    case offline
    /// The provider answered, but not in a shape Zing understands (or every
    /// route failed). The string is a short technical detail for logs.
    case unavailable(String)

    /// Short, human message for the panel.
    var title: String {
        switch self {
        case .offline: return "You’re offline"
        case .unavailable: return "Can’t load GIFs from Tenor"
        }
    }

    var detail: String {
        switch self {
        case .offline:
            return "Zing can’t reach Tenor. Check your connection and try again — or press Esc for your saved GIFs."
        case .unavailable:
            return "Tenor may have changed something. Try again in a moment — if it keeps happening, Zing needs an update."
        }
    }
}
