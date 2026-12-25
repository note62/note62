import Foundation
import Observation
import VaultKit

/// A note quick open can offer: what it is called, what it is also called (aliases from the frontmatter) and
/// where it is.
public struct QuickOpenCandidate: Sendable, Hashable {
    public var path: String
    public var title: String
    public var aliases: [String]

    public init(path: String, title: String, aliases: [String] = []) {
        self.path = path
        self.title = title
        self.aliases = aliases
    }

    /// The file name without `.md`.
    var fileName: String { LockedNoteName.stem(VaultPath.name(of: path)) }
    var folder: String { VaultPath.parent(of: path) }
}

/// One line of the quick open list.
public struct QuickOpenResult: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let title: String
    /// The folder of the note (empty in the root of the vault).
    public let folder: String
    /// The alias that matched, when the title did not.
    public let matchedAlias: String?
    public let isRecent: Bool
}

/// The model of the quick open window (⌘O): a query, the ranked notes and the selected one.
///
/// Ranking: the best match of the title, an alias or the path (the title counts most); an empty query lists the
/// recently opened notes first, then the others by title. When nothing matches, ``canCreate`` is set and Enter
/// creates a note named like the query.
@MainActor
@Observable
public final class QuickOpenModel {
    public var query = "" {
        didSet { if query != oldValue { refresh() } }
    }
    public private(set) var results: [QuickOpenResult] = []
    public private(set) var selectedIndex = 0

    @ObservationIgnored private var candidates: [QuickOpenCandidate]
    @ObservationIgnored private var recents: [String]
    @ObservationIgnored private let limit: Int

    public init(candidates: [QuickOpenCandidate] = [], recents: [String] = [], limit: Int = 50) {
        self.candidates = candidates
        self.recents = recents
        self.limit = limit
        refresh()
    }

    /// Replaces the notes (the index changed); the selection stays on the same note when it is still listed.
    public func setCandidates(_ candidates: [QuickOpenCandidate]) {
        self.candidates = candidates
        refresh()
    }

    public var selected: QuickOpenResult? {
        results.indices.contains(selectedIndex) ? results[selectedIndex] : nil
    }

    /// There is a query and no note matches it: Enter creates a note.
    public var canCreate: Bool {
        !trimmedQuery.isEmpty && results.isEmpty
    }

    public var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    public func moveSelection(by offset: Int) {
        guard !results.isEmpty else { return }
        selectedIndex = min(max(selectedIndex + offset, 0), results.count - 1)
    }

    public func select(_ index: Int) {
        if results.indices.contains(index) { selectedIndex = index }
    }

    private func refresh() {
        let previous = selected?.path
        let recentRank = Dictionary(
            recents.enumerated().map { (VaultPath.normalized($1), $0) }, uniquingKeysWith: { first, _ in first })
        let words = FuzzyMatcher.words(query)
        let characters = words.map(Array.init)
        var ranked: [Ranked] = []
        for candidate in candidates {
            let recent = recentRank[VaultPath.normalized(candidate.path)]
            if words.isEmpty {
                ranked.append(Ranked(candidate: candidate, score: 0, alias: nil, recent: recent))
                continue
            }
            guard let match = FoldedCandidate(candidate).bestScore(characters) else { continue }
            // A recently opened note wins ties and gets a small push.
            let boost = recent.map { 20.0 - Double(min($0, 19)) } ?? 0
            ranked.append(Ranked(candidate: candidate, score: match.score + boost, alias: match.alias, recent: recent))
        }
        ranked.sort { lhs, rhs in
            if words.isEmpty {
                switch (lhs.recent, rhs.recent) {
                case (let left?, let right?): return left < right
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): break
                }
                return QuickOpenCandidate.titleOrder(lhs.candidate, rhs.candidate)
            }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return QuickOpenCandidate.titleOrder(lhs.candidate, rhs.candidate)
        }
        results = ranked.prefix(limit).map {
            QuickOpenResult(
                path: $0.candidate.path, title: $0.candidate.title, folder: $0.candidate.folder,
                matchedAlias: $0.alias, isRecent: $0.recent != nil)
        }
        if let previous, let index = results.firstIndex(where: { $0.path == previous }) {
            selectedIndex = index
        } else {
            selectedIndex = 0
        }
    }

    private struct Ranked {
        var candidate: QuickOpenCandidate
        var score: Double
        var alias: String?
        var recent: Int?
    }
}

extension QuickOpenCandidate {
    /// The order of notes that match equally well: by title, then by path.
    static func titleOrder(_ lhs: QuickOpenCandidate, _ rhs: QuickOpenCandidate) -> Bool {
        let order = lhs.title.localizedStandardCompare(rhs.title)
        if order != .orderedSame { return order == .orderedAscending }
        return lhs.path < rhs.path
    }
}

/// A candidate with its names folded for matching.
struct FoldedCandidate: Sendable {
    let candidate: QuickOpenCandidate
    private let title: [Character]
    /// `nil` when it is the title.
    private let fileName: [Character]?
    private let aliases: [[Character]]
    private let path: [Character]

    init(_ candidate: QuickOpenCandidate) {
        func folded(_ text: String) -> [Character] { Array(FuzzyMatcher.fold(text)) }
        self.candidate = candidate
        title = folded(candidate.title)
        fileName = candidate.fileName == candidate.title ? nil : folded(candidate.fileName)
        aliases = candidate.aliases.map(folded)
        path = folded(LockedNoteName.stem(candidate.path))
    }

    /// The best of title (and file name), aliases and path; the title weighs most.
    func bestScore(_ words: [[Character]]) -> (score: Double, alias: String?)? {
        var best: (score: Double, alias: String?)?
        func consider(_ value: Double?, alias: String? = nil) {
            guard let value else { return }
            if best == nil || value > best!.score { best = (value, alias) }
        }
        consider(FuzzyMatcher.score(words: words, inFolded: title).map { $0 + 100 })
        if let fileName {
            consider(FuzzyMatcher.score(words: words, inFolded: fileName).map { $0 + 90 })
        }
        for (index, alias) in aliases.enumerated() {
            consider(FuzzyMatcher.score(words: words, inFolded: alias).map { $0 + 80 }, alias: candidate.aliases[index])
        }
        consider(FuzzyMatcher.score(words: words, inFolded: path))
        return best
    }
}
