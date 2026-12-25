import EditorKit
import Foundation
import IndexKit
import Observation
import TasksKit
import VaultKit

/// The search of the window under the icon in the menu bar (issue #1303): the search of the vault for the notes, and
/// the open and in-progress tasks of any date whose text has all the words.
@MainActor
@Observable
public final class MenuWindowSearchModel {
    /// The search of the notes; its results, its phase and the opening of a result are the ones of the vault search.
    public let notes: VaultSearchModel
    public private(set) var tasks: [TaskViewRow] = []

    public var query = "" {
        didSet {
            guard query != oldValue else { return }
            notes.query = query
            refreshTasks()
        }
    }

    /// Something is typed: the results replace the note and the tasks.
    public var isSearching: Bool { !SearchQuery(query).isEmpty }

    @ObservationIgnored private unowned let session: VaultSession
    @ObservationIgnored private let limit: Int
    @ObservationIgnored private var task: Task<Void, Never>?

    public init(session: VaultSession, debounce: Duration = .milliseconds(120), limit: Int = 20) {
        self.session = session
        self.limit = limit
        notes = VaultSearchModel(session: session, debounce: debounce, limit: limit)
    }

    /// Searches again (the index changed).
    public func refresh() {
        notes.refresh()
        refreshTasks()
    }

    /// Waits until the search that is running is done (tests).
    public func settle() async {
        await notes.settle()
        await task?.value
    }

    /// Opens the note of a found task at its line.
    public func open(_ row: TaskViewRow) {
        session.open(row.notePath, line: .disk(DiskLine(row.line)))
    }

    private func refreshTasks() {
        task?.cancel()
        let parsed = SearchQuery(query)
        guard !parsed.isEmpty, let index = session.index,
            let context = TaskViewContext(now: Date(), timeZone: .current)
        else {
            tasks = []
            return
        }
        let limit = limit
        task = Task { [weak self] in
            let found = (try? await Self.candidates(index, context: context)) ?? []
            guard !Task.isCancelled, let self else { return }
            tasks = found.lazy
                .filter { !self.session.isLockedPath($0.notePath) && Self.matches(parsed, $0) }
                .prefix(limit)
                .map { TaskViewRow($0, context: context) }
        }
    }

    /// The tasks the search looks through: the open and in-progress ones, as in the view by area. Which states are
    /// searched is chosen here only.
    nonisolated private static func candidates(
        _ index: VaultIndex, context: TaskViewContext
    ) async throws -> [IndexedTask] {
        try await TaskViewModel.openTasks(index, context: context)
    }

    /// Every word and phrase is in the text or the tags of the task (without regard to case and accents), every
    /// `tag:` is one of its tags and every `path:` is in the path of its note.
    nonisolated static func matches(_ query: SearchQuery, _ task: IndexedTask) -> Bool {
        let text = FuzzyMatcher.fold(([task.task.text] + task.task.tags.map { "#" + $0 }).joined(separator: " "))
        let path = FuzzyMatcher.fold(task.notePath)
        let tags = Set(task.task.tags.map(TagKey.of))
        return (query.words + query.phrases).allSatisfy { text.contains(FuzzyMatcher.fold($0)) }
            && query.tags.allSatisfy { tags.contains(TagKey.of($0)) }
            && query.paths.allSatisfy { path.contains(FuzzyMatcher.fold($0)) }
    }
}
