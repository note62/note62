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
    /// For ``Kind/nameNotNFC``: the name (in NFC) of the file that is synchronized and that this name collides with
    /// after normalization. `nil` when no such file is on the server, or when the listing did not show it.
    public var collidesWith: String?
    /// For ``Kind/nameNotNFC`` of a folder: the folder of the plain name is on the server too. It is not a collision
    /// that can be repaired like that of a file, it only says that the plain folder is synchronized.
    public var hasFolderTwin: Bool?

    public init(kind: Kind, name: String, collidesWith: String? = nil) {
        self.kind = kind
        self.name = name
        self.collidesWith = collidesWith
    }

    /// `issues` where every name that is not in NFC and whose NFC form is among `kept` says which file it collides with.
    public static func markingCollisions(
        _ issues: [ListingIssue], keptPaths kept: Set<String>, keptFolders: Set<String> = []
    ) -> [ListingIssue] {
        issues.map { issue in
            guard issue.kind == .nameNotNFC, issue.collidesWith == nil else { return issue }
            let composed = issue.name.precomposedStringWithCanonicalMapping
            var marked = issue
            // Adapters name a folder with or without the trailing slash.
            if keptFolders.contains(composed.hasSuffix("/") ? String(composed.dropLast()) : composed) {
                marked.hasFolderTwin = true
            } else if kept.contains(composed) {
                marked.collidesWith = composed
            }
            return marked
        }
    }

    /// What to keep after a listing. A complete listing says everything that is wrong now; an incremental one only
    /// what it saw, so what was known before stays until a complete listing says otherwise.
    public static func updated(_ known: [ListingIssue], with seen: [ListingIssue], complete: Bool) -> [ListingIssue] {
        guard !complete else { return seen }
        // The same name seen again keeps what is known of it (a change listing does not see the file it collides with).
        let merged = known.map { old in
            old.collidesWith != nil || old.hasFolderTwin == true
                ? old : (seen.first { $0.kind == old.kind && $0.name == old.name } ?? old)
        }
        return merged + seen.filter { new in !merged.contains { $0.kind == new.kind && $0.name == new.name } }
    }

    /// Whether an incremental listing says something about a known issue, so that the issue may be repaired, renamed
    /// or removed: the adapter reports the same name again (a change list names the raw name that was touched), or
    /// the listing names its path (as a changed file, a deletion, or a folder listed in full). What it does not say
    /// anything about stays reported, because only a complete listing can tell that it is gone.
    public static func touched(_ known: [ListingIssue], by listing: RemoteListing, seen: [ListingIssue]) -> Bool {
        let named = Set(listing.entries.map(\.path)).union(listing.deleted)
        let folders = (listing.deleted + listing.completeFolders).map { VaultPath.normalized($0) + "/" }
        return known.contains { issue in
            // What the adapter knows about a collision is no part of the name: an incremental listing reports it without.
            if seen.contains(where: { $0.kind == issue.kind && $0.name == issue.name }) { return true }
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
        case .nameNotNFC:
            collidesWith.map { "name not in NFC on the server, collides with \($0): \(name)" }
                ?? "name not in NFC on the server: \(name)"
        case .duplicateName: "duplicate name: \(name)"
        case .foreignName, .unopenableName: name
        }
    }
}

extension SyncAdapter {
    /// Adapters that leave names out of a listing say which; the default is none.
    public func listingProblems() async -> [ListingIssue] { [] }

    /// Adapters that cannot address a name by the way the server spells it refuse to repair it.
    public func removeUnaddressableName(_ issue: ListingIssue) async throws {
        throw SyncAdapterError.rejected("the adapter cannot remove this name")
    }
}
