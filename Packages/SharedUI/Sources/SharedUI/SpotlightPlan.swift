import Foundation
import LockKit
import VaultKit

// What Note62 puts into the system search (docs/10, "Spotlight"). Everything in this file is pure: it decides which
// notes are indexed and what has to change in the system index; `SpotlightSynchronizer` does the reading and the
// calls, and the app target owns the only code that touches Core Spotlight.

/// What the user chose about Spotlight. Applies to every vault.
public struct SpotlightSettings: Sendable, Codable, Equatable {
    /// Whether the notes are indexed at all ("Celé indexování jde vypnout").
    public var isEnabled = true
    /// Vault-relative folders whose notes are not indexed (subfolders included).
    public var excludedFolders: [String] = []

    public init(isEnabled: Bool = true, excludedFolders: [String] = []) {
        self.isEnabled = isEnabled
        self.excludedFolders = excludedFolders
    }

    func excludes(_ path: String) -> Bool {
        excludedFolders.contains { !$0.isEmpty && VaultPath.isDescendant(path, of: $0) }
    }
}

/// A note the index of Note62 knows, as the planner sees it.
public struct SpotlightCandidate: Sendable, Equatable {
    public var path: String
    public var title: String
    /// The tags of the note, as the author wrote them (without `#`).
    public var tags: [String]
    /// The hash of the text from the index: it changes when the text does.
    public var hash: String

    public init(path: String, title: String, tags: [String], hash: String) {
        self.path = path
        self.title = title
        self.tags = tags
        self.hash = hash
    }

    /// What decides whether the entry in the system index is current.
    var fingerprint: String { [hash, title, tags.joined(separator: ",")].joined(separator: "\u{1F}") }
}

/// One note in the system index.
public struct SpotlightItem: Sendable, Equatable {
    /// The unique identifier in the system index (``SpotlightIdentifier``).
    public var id: String
    public var vaultID: UUID
    public var path: String
    public var title: String
    /// The first characters of the text.
    public var excerpt: String
    public var tags: [String]
    /// The fingerprint of the candidate it was made from.
    public var fingerprint: String
}

/// The identifiers of the entries: the vault and the path in it, so a tap in Spotlight finds the note.
public enum SpotlightIdentifier {
    private static let separator = ":"

    public static func make(vault: UUID, path: String) -> String { vault.uuidString + separator + path }

    /// The domain of the entries of a vault (they are removed together).
    public static func domain(vault: UUID) -> String { "com.note62.vault." + vault.uuidString }

    public static func parse(_ identifier: String) -> (vault: UUID, path: String)? {
        guard let cut = identifier.range(of: separator),
            let vault = UUID(uuidString: String(identifier[..<cut.lowerBound])),
            cut.upperBound < identifier.endIndex
        else { return nil }
        return (vault, String(identifier[cut.upperBound...]))
    }
}

/// What has to change in the system index so it matches the vault.
public struct SpotlightPlan: Equatable, Sendable {
    /// Notes that are new or changed since they were indexed.
    public var toIndex: [SpotlightCandidate] = []
    /// Identifiers to remove: notes that are gone, locked, excluded or switched off.
    public var toRemove: [String] = []

    public var isEmpty: Bool { toIndex.isEmpty && toRemove.isEmpty }
}

public enum SpotlightPlanner {
    /// How many characters of the text go to the index.
    public static let excerptLimit = 500

    /// How long an entry stays in the system index (its expiration date; without one the system drops it by itself
    /// after a month).
    public static let itemLifetime: TimeInterval = 90 * 24 * 3600
    /// After this time since the last build from scratch the vault is built again, well before the oldest entry
    /// that no change touched would expire.
    public static let itemRenewal: TimeInterval = itemLifetime / 2

    /// Whether a note may be in the system index: not locked (itself or through its folder), not in an excluded folder,
    /// not internal (`.note62`, hidden folders).
    public static func isIndexable(path: String, lockedFolders: Set<String>, settings: SpotlightSettings) -> Bool {
        guard settings.isEnabled else { return false }
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty, !components.contains(where: { $0.hasPrefix(".") }) else { return false }
        guard !LockedNoteName.isLocked(VaultPath.name(of: path)), VaultPath.name(of: path).lowercased().hasSuffix(".md")
        else { return false }
        guard !LockedFolderStorage.isLocked(folder: VaultPath.parent(of: path), among: lockedFolders) else {
            return false
        }
        return !settings.excludes(path)
    }

    /// The difference between the vault and what the system index holds. `indexed` maps the identifier of every entry
    /// made so far to the fingerprint it was made from.
    public static func plan(
        vault: UUID, candidates: [SpotlightCandidate], lockedFolders: Set<String>, settings: SpotlightSettings,
        indexed: [String: String]
    ) -> SpotlightPlan {
        var plan = SpotlightPlan()
        var wanted: Set<String> = []
        for candidate in candidates
        where isIndexable(path: candidate.path, lockedFolders: lockedFolders, settings: settings) {
            let id = SpotlightIdentifier.make(vault: vault, path: candidate.path)
            wanted.insert(id)
            if indexed[id] != candidate.fingerprint { plan.toIndex.append(candidate) }
        }
        plan.toRemove = indexed.keys.filter { !wanted.contains($0) }.sorted()
        return plan
    }

    /// The entries of a vault that are not allowed now, judged by their identifiers alone (no session of the vault is
    /// needed): all of them when indexing is off, those in excluded or locked folders otherwise. With `isPresent`
    /// also those whose note is not there as a plain note any more (deleted, renamed, locked): that is for entries
    /// that were being published while the note changed.
    public static func idsToRemove(
        indexed: [String], settings: SpotlightSettings, lockedFolders: Set<String> = [],
        isPresent: ((String) -> Bool)? = nil
    ) -> [String] {
        indexed.filter { id in
            guard let parsed = SpotlightIdentifier.parse(id) else { return true }
            guard isIndexable(path: parsed.path, lockedFolders: lockedFolders, settings: settings) else { return true }
            return isPresent.map { !$0(parsed.path) } ?? false
        }.sorted()
    }

    /// The entry for a candidate and the text of its note.
    public static func item(vault: UUID, candidate: SpotlightCandidate, text: String) -> SpotlightItem {
        SpotlightItem(
            id: SpotlightIdentifier.make(vault: vault, path: candidate.path), vaultID: vault, path: candidate.path,
            title: candidate.title, excerpt: excerpt(from: text), tags: candidate.tags,
            fingerprint: candidate.fingerprint)
    }

    /// The first ``excerptLimit`` characters of the text without its frontmatter, the white space collapsed.
    public static func excerpt(from text: String) -> String {
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        let isFence = { (line: String) in ["---", "..."].contains(line.trimmingCharacters(in: .whitespaces)) }
        let opensFrontmatter = lines.first.map { $0.trimmingCharacters(in: .whitespaces) == "---" } ?? false
        if opensFrontmatter, let end = lines.dropFirst().firstIndex(where: isFence) { lines.removeFirst(end + 1) }
        var result = ""
        for line in lines {
            for word in line.split(whereSeparator: \.isWhitespace) {
                if !result.isEmpty { result += " " }
                result += word
                if result.count >= excerptLimit { return String(result.prefix(excerptLimit)) }
            }
        }
        return result
    }
}
