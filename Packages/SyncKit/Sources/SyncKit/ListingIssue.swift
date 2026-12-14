import Foundation
import VaultKit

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

    /// Whether an incremental listing says something about a known issue, so that the issue may be repaired, renamed
    /// or removed: the adapter reports the same name again (a change list names the raw name that was touched), or
    /// the listing names its path (as a changed file, a deletion, or a folder listed in full). What it does not say
    /// anything about stays reported, because only a complete listing can tell that it is gone.
    public static func touched(_ known: [ListingIssue], by listing: RemoteListing, seen: [ListingIssue]) -> Bool {
        let named = Set(listing.entries.map(\.path)).union(listing.deleted)
        let folders = (listing.deleted + listing.completeFolders).map { VaultPath.normalized($0) + "/" }
        return known.contains { issue in
            if seen.contains(issue) { return true }
            switch issue.kind {
            case .nameNotNFC, .duplicateName:
                let path = VaultPath.normalized(issue.name)
                return named.contains(path) || folders.contains { path.hasPrefix($0) }
            case .foreignName, .unopenableName: return false
            }
        }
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
