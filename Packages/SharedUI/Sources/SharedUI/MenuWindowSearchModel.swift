import EditorKit
import Foundation
import IndexKit
import Observation
import TasksKit
import VaultKit

/// One result of the search of the window under the icon: the notes come first, then the tasks.
public enum MenuWindowHit: Identifiable, Hashable, Sendable {
    case note(SearchResult)
    case task(TaskViewRow)

    public var id: String {
        switch self {
        case .note(let note): "note:" + note.path
        case .task(let row): "task:" + row.id
        }
    }

    /// The note that the hit opens.
    public var path: String {
        switch self {
        case .note(let note): note.path
        case .task(let row): row.notePath
        }
    }
}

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
            selectedID = nil
            notes.query = query
            refreshTasks()
        }
    }

    /// Something is typed: the results replace the note and the tasks.
    public var isSearching: Bool { !SearchQuery(query).isEmpty }

    /// Why the last click on a box was not written.
    public var failure: TaskEditFailure? { editor.failure }

    private var selectedID: String?
    /// The query that ``tasks`` answer.
    private var tasksQuery = ""
    /// Writes the changes like every view of tasks does.
    private let editor: TaskViewModel
    /// The lines of the tasks checked here, which the index may still report as open.
    @ObservationIgnored private var checked: [String: String] = [:]
    @ObservationIgnored private unowned let session: VaultSession
    @ObservationIgnored private let limit: Int
    @ObservationIgnored private var task: Task<Void, Never>?

    public init(session: VaultSession, debounce: Duration = .milliseconds(120), limit: Int = 20) {
        self.session = session
        self.limit = limit
        notes = VaultSearchModel(session: session, debounce: debounce, limit: limit)
        editor = TaskViewModel(session: session, kind: .today)
    }

    // MARK: Results

    /// Everything found, in the order it is shown.
    public var hits: [MenuWindowHit] { notes.results.map(MenuWindowHit.note) + tasks.map(MenuWindowHit.task) }

    /// What Return opens: the first result until the arrows choose another one.
    public var selected: MenuWindowHit? {
        let hits = hits
        return hits.first { $0.id == selectedID } ?? hits.first
    }

    public func moveSelection(by offset: Int) {
        let hits = hits
        guard let selected, let index = hits.firstIndex(of: selected) else { return }
        selectedID = hits[min(max(index + offset, 0), hits.count - 1)].id
    }

    /// Both searches have answered what is typed, and neither found anything.
    public var foundNothing: Bool {
        isSearching && notes.phase == .noResults && tasksQuery == query && tasks.isEmpty
    }

    /// Whether a task checked here is still held back from the results (tests).
    var holdsBack: Bool { !checked.isEmpty }

    /// Whether the field takes the keyboard back from a note that has just appeared (which takes it for itself):
    /// the window was opened for a search, or something is typed already.
    public func keepsKeyboard(openedFor focus: MenuWindow.Focus?) -> Bool {
        focus == .search || !query.isEmpty
    }

    /// Esc: empties the search. Returns `false` when there was nothing to empty (Esc is for the window then).
    public func clear() -> Bool {
        guard !query.isEmpty else { return false }
        query = ""
        return true
    }

    /// A click on the box of a found task: it becomes done, and leaves the results (they list open tasks).
    public func toggle(_ row: TaskViewRow) {
        guard let today = TaskDate(Date(), in: .current) else { return }
        guard editor.apply(.setState(.done, today: today), to: row) else {
            // The note changed under the list: search it again.
            refreshTasks()
            return
        }
        checked[row.id] = row.task.source
        tasks.removeAll { $0.id == row.id }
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

    /// The text of a found task with its links shown by their labels.
    public func textParts(of row: TaskViewRow) -> [TaskTextPart] { session.textParts(of: row) }

    private func refreshTasks() {
        task?.cancel()
        let parsed = SearchQuery(query)
        guard !parsed.isEmpty, let index = session.index,
            let context = TaskViewContext(now: Date(), timeZone: .current)
        else {
            tasks = []
            tasksQuery = ""
            return
        }
        let limit = limit
        let asked = query
        task = Task { [weak self] in
            let found = (try? await Self.candidates(index, context: context)) ?? []
            guard !Task.isCancelled, let self else { return }
            // The index caught up with a click, or the line was changed by somebody else: nothing is held back then.
            checked = checked.filter { id, source in found.contains { $0.id == id && $0.task.source == source } }
            tasks = found.lazy
                .filter { !self.session.isLockedPath($0.notePath) && Self.matches(parsed, $0) }
                .filter { self.checked[$0.id] != $0.task.source }
                .prefix(limit)
                .map { TaskViewRow($0, context: context) }
            tasksQuery = asked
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
