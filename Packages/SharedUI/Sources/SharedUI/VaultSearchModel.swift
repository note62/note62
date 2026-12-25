import EditorKit
import Foundation
import IndexKit
import Observation
import VaultKit

/// One result of the vault search: a note and the text around the match.
public struct SearchResult: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let title: String
    public let folder: String
    /// The text around the match (empty when the note was found by `tag:` or `path:` only).
    public let snippet: String
    /// Character offsets of the matched words in ``snippet``.
    public let highlights: [Range<Int>]
    /// The 0-based line of the part of the note that was found by its meaning.
    public let line: Int?
    /// The attachment (path) whose text matched: an image or a PDF the note uses (docs/17).
    public let attachment: String?

    public init(
        path: String, title: String, folder: String, snippet: String, highlights: [Range<Int>], line: Int? = nil,
        attachment: String? = nil
    ) {
        self.path = path
        self.title = title
        self.folder = folder
        self.snippet = snippet
        self.highlights = highlights
        self.line = line
        self.attachment = attachment
    }

    /// The file name of ``attachment``.
    public var attachmentName: String? { attachment.map { VaultPath.name(of: $0) } }

    /// The snippet with the matches in bold.
    public var attributedSnippet: AttributedString {
        var text = AttributedString(snippet)
        for range in highlights {
            let characters = text.characters
            guard range.upperBound <= characters.count else { continue }
            let start = characters.index(characters.startIndex, offsetBy: range.lowerBound)
            let end = characters.index(start, offsetBy: range.count)
            text[start..<end].inlinePresentationIntent = .stronglyEmphasized
        }
        return text
    }
}

/// What the search shows.
public enum SearchPhase: Equatable, Sendable {
    /// Nothing typed.
    case idle
    case searching
    case results
    case noResults
    /// The index is not open (it failed, or the vault has none).
    case unavailable
    case failed(String)
}

/// The model of the vault search (⌘K): the query, debounced full text search in the index with the operators
/// `tag:` and `path:`, and the selected result. The search runs in the index (off the main thread); results of
/// an older query never replace those of a newer one. When the index changes while the search is open
/// (``VaultSession/indexRevision``), call ``refresh()`` to search again.
@MainActor
@Observable
public final class VaultSearchModel {
    public var query = "" {
        didSet { if query != oldValue { scheduleSearch(debounced: true) } }
    }
    public private(set) var results: [SearchResult] = []
    public private(set) var phase: SearchPhase = .idle
    public private(set) var selectedIndex = 0
    /// How the results are ranked: the full text and the meaning together, or one of them (for tuning).
    public var ranking: SearchMode = .hybrid {
        didSet { if ranking != oldValue { scheduleSearch(debounced: false) } }
    }

    @ObservationIgnored private unowned let session: VaultSession
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private let limit: Int
    @ObservationIgnored private var task: Task<Void, Never>?

    public init(session: VaultSession, debounce: Duration = .milliseconds(120), limit: Int = 50) {
        self.session = session
        self.debounce = debounce
        self.limit = limit
    }

    public var parsedQuery: SearchQuery { SearchQuery(query) }

    public var selected: SearchResult? {
        results.indices.contains(selectedIndex) ? results[selectedIndex] : nil
    }

    public func moveSelection(by offset: Int) {
        guard !results.isEmpty else { return }
        selectedIndex = min(max(selectedIndex + offset, 0), results.count - 1)
    }

    public func select(_ index: Int) {
        if results.indices.contains(index) { selectedIndex = index }
    }

    /// The search by meaning lost its model (it was switched off): a ranking that needs one is replaced by the
    /// combined one, which works with the full text alone, so the open search does not fail with no way back.
    public func resetRankingIfUnavailable() {
        if session.embedder == nil, ranking == .semantic { ranking = .hybrid }
    }

    /// Searches again now (the index changed).
    public func refresh() {
        scheduleSearch(debounced: false)
    }

    /// Waits until the search that is running is done (tests).
    public func settle() async {
        await task?.value
    }

    private func scheduleSearch(debounced: Bool) {
        task?.cancel()
        let parsed = parsedQuery
        guard !parsed.isEmpty else {
            results = []
            selectedIndex = 0
            phase = .idle
            return
        }
        if results.isEmpty { phase = .searching }
        let delay = debounced ? debounce : .zero
        let limit = limit
        let ranking = ranking
        task = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            guard let index = self.session.index else {
                self.markUnavailable()
                return
            }
            let embedder = self.session.embedder
            // Switched off, the text of attachments is not used even before it is removed.
            let attachments = self.session.readsAttachments
            let outcome = await Task.detached(priority: .userInitiated) { () -> Result<[SearchResult], SearchFailure> in
                do {
                    return .success(
                        try await Self.find(
                            parsed, index, limit: limit, embedder: embedder, mode: ranking, attachments: attachments))
                } catch {
                    return .failure(SearchFailure(message: (error as NSError).localizedDescription))
                }
            }.value
            guard !Task.isCancelled else { return }
            self.finish(outcome)
        }
    }

    private func markUnavailable() {
        results = []
        selectedIndex = 0
        // Still opening: the search runs again when the index is there.
        phase = session.indexState == .building ? .searching : .unavailable
    }

    private func finish(_ outcome: Result<[SearchResult], SearchFailure>) {
        switch outcome {
        case .success(let found):
            let previous = selected?.path
            results = found
            selectedIndex = previous.flatMap { path in found.firstIndex { $0.path == path } } ?? 0
            phase = found.isEmpty ? .noResults : .results
        case .failure(let failure):
            results = []
            selectedIndex = 0
            phase = .failed(failure.message)
        }
    }

    // MARK: Opening a result

    /// Opens the selected result in the vault window at the line of the first match.
    public func openSelected() async {
        guard let result = selected else { return }
        await open(result)
    }

    public func open(_ result: SearchResult, inNewTab: Bool = false) async {
        let parsed = parsedQuery
        let vault = session.vault
        let path = result.path
        let found = result.line
        // The line of the words when the note has them; else the part that was found by its meaning.
        let line = await OffMain.job { () -> Int? in
            guard !parsed.words.isEmpty || !parsed.phrases.isEmpty,
                let text = try? vault.readNote(at: path)
            else { return found }
            return LineLocator.firstLine(matching: parsed, in: text) ?? found
        }.value
        session.open(path, line: line.map { .disk(DiskLine($0)) }, inNewTab: inNewTab)
    }

    // MARK: Index query (off the main thread)

    /// - Parameter batch: how many ranked matches are fetched when `tag:` or `path:` filter them afterwards (more
    ///   are fetched until `limit` notes pass the filters or the matches run out).
    nonisolated static func find(
        _ query: SearchQuery, _ index: VaultIndex, limit: Int, batch: Int = 500, embedder: (any TextEmbedder)? = nil,
        mode: SearchMode = .hybrid, attachments: Bool = true
    ) async throws -> [SearchResult] {
        var allowed: Set<String>?
        for tag in query.tags {
            let paths = Set(try await index.notes(taggedWith: tag).map { VaultPath.normalized($0.path) })
            allowed = allowed.map { $0.intersection(paths) } ?? paths
        }
        func matchesPaths(_ path: String) -> Bool {
            let folded = FuzzyMatcher.fold(path)
            return query.paths.allSatisfy { folded.contains(FuzzyMatcher.fold($0)) }
        }
        func keep(_ note: IndexedNote) -> Bool {
            (allowed?.contains(VaultPath.normalized(note.path)) ?? true) && matchesPaths(note.path)
        }

        if !query.text.isEmpty {
            // The filters run after the ranking: with a common word the notes that pass them may all be beyond
            // the first matches, so more are fetched until enough pass or the matches are exhausted.
            let filtered = allowed != nil || !query.paths.isEmpty
            var fetch = filtered ? max(batch, limit) : limit
            var allowAttachment: (@Sendable (String) -> Bool)?
            if !attachments { allowAttachment = { _ in false } }
            while true {
                let hits = try await index.hybridSearch(
                    query.text, embedder: embedder, mode: mode, limit: fetch, allowNote: Self.opensInTab,
                    allowAttachment: allowAttachment)
                var results: [SearchResult] = []
                for hit in hits where keep(hit.note) {
                    results.append(
                        SearchResult(
                            path: hit.note.path, title: hit.note.title, folder: VaultPath.parent(of: hit.note.path),
                            snippet: hit.snippet.text, highlights: offsets(of: hit.snippet), line: hit.line,
                            attachment: hit.attachment))
                    if results.count == limit { break }
                }
                if results.count == limit || hits.count < fetch || !filtered || fetch >= maxFiltered { return results }
                fetch = min(fetch * 4, maxFiltered)
            }
        }
        // Only operators: the notes that match them, by path.
        return try await index.notes().filter(keep).prefix(limit).map {
            SearchResult(
                path: $0.path, title: $0.title, folder: VaultPath.parent(of: $0.path), snippet: "", highlights: [])
        }
    }

    /// Whether a found file can be opened: a note, or a data file (#832: JSON and YAML, in a tab on the Mac and in
    /// Quick Look elsewhere; XML and HTML follow with their own parts). Refused files are dropped before the limit
    /// counts, so they do not take the places of the notes.
    private nonisolated static let opensInTab: @Sendable (String) -> Bool = { path in
        (path as NSString).pathExtension.lowercased() == "md"
            || DataFile.isDataFile(path)
    }

    /// The most matches that are fetched to apply `tag:` and `path:` to.
    private nonisolated static let maxFiltered = 100_000

    private nonisolated static func offsets(of snippet: Snippet) -> [Range<Int>] {
        snippet.highlights.map { range in
            let lower = snippet.text.distance(from: snippet.text.startIndex, to: range.lowerBound)
            let upper = snippet.text.distance(from: snippet.text.startIndex, to: range.upperBound)
            return lower..<upper
        }
    }
}

private struct SearchFailure: Error, Sendable {
    let message: String
}
