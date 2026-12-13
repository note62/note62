import Foundation

/// Something on the remote side that a listing left out, so the engine neither reads, writes nor deletes it.
public struct ListingIssue: Sendable, Equatable, Hashable, Codable {
    public enum Kind: String, Sendable, Equatable, Hashable, Codable {
        /// The server stores the name in another normalization (NFD); it cannot be addressed by its NFC form.
        case nameNotNFC
        /// Two names became the same one after normalization; the first was kept.
        case duplicateName
        /// Not a file of this vault (an encrypted store holds a name that is not an encrypted name of it).
        case foreignName
        /// Has the shape of an encrypted name of this vault and does not open (a proxy changed its letter case, a
        /// newer format). Deletions are not applied while it is there, because the listing is not trusted.
        case unopenableName
    }

    public var kind: Kind
    /// The name as the server reports it.
    public var name: String

    public init(kind: Kind, name: String) {
        self.kind = kind
        self.name = name
    }

    /// What to keep after a listing. A complete listing says everything that is wrong now; an incremental one only
    /// what it saw, so what was known before stays until a complete listing says otherwise.
    public static func updated(_ known: [ListingIssue], with seen: [ListingIssue], complete: Bool) -> [ListingIssue] {
        guard !complete else { return seen }
        return known + seen.filter { !known.contains($0) }
    }

    /// The text of ``SyncAdapter``'s `listingIssues()` for diagnostics (English, not for the user interface).
    public var description: String {
        switch kind {
        case .nameNotNFC: "name not in NFC on the server: \(name)"
        case .duplicateName: "duplicate name: \(name)"
        case .foreignName, .unopenableName: name
        }
    }
}

extension SyncAdapter {
    /// Adapters that leave names out of a listing say which; the default is none.
    public func listingProblems() async -> [ListingIssue] { [] }
}
