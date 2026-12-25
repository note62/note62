import Foundation
import IndexKit
import Observation
import TasksKit
import VaultKit

/// The tasks of the window under the icon in the menu bar (issue #1303): the overdue ones, those of today and at the
/// end those completed today, whatever day they were due.
public struct MenuWindowTaskList: Equatable, Sendable {
    /// How many tasks the window lists.
    public static let limit = 10

    /// The tasks listed, at most ``limit``.
    public var rows: [TaskViewRow] = []
    /// How many more there are ("N more in the app").
    public var moreCount = 0
    /// "2 of 6 done": the completed ones among all of today's, listed or not.
    public var doneCount = 0
    public var totalCount = 0

    public init() {}

    /// Takes from `rows` what belongs to `day` and orders it; inside each of the three groups the order of `rows`
    /// stays. A done task without the date of its completion is left out: nothing says it was completed today.
    public init(rows: [TaskViewRow], day: TaskDate, limit: Int = MenuWindowTaskList.limit) {
        let open = rows.filter { row in
            (row.task.state == .open || row.task.state == .inProgress) && (row.task.due.map { $0.date <= day } ?? false)
        }
        let done = rows.filter { $0.task.state == .done && $0.task.completedOn == day }
        let all = open.filter(\.isOverdue) + open.filter { !$0.isOverdue } + done
        self.rows = Array(all.prefix(limit))
        moreCount = all.count - self.rows.count
        doneCount = done.count
        totalCount = all.count
    }
}

/// Reads ``MenuWindowTaskList`` from the index and checks and unchecks its tasks. The window calls ``reload(now:)``
/// when it opens and when `indexRevision`, `dayRevision` or `indexState` of the session change.
@MainActor
@Observable
public final class MenuWindowTasksModel {
    public private(set) var list = MenuWindowTaskList()
    /// False until the first evaluation.
    public private(set) var isLoaded = false
    /// Why the last evaluation failed (the index could not be read).
    public private(set) var loadFailure: String?
    /// Why the last click was not written.
    public var failure: TaskEditFailure? { editor.failure }
    public func dismissFailure() { editor.dismissFailure() }

    /// A click that the index does not show yet.
    private struct Pending {
        /// The lines of the task before the click, which the index may still report.
        var stale: Set<String>
        var row: TaskViewRow
    }

    @ObservationIgnored private unowned let session: VaultSession
    /// Writes the changes like every view of tasks does.
    private let editor: TaskViewModel
    @ObservationIgnored private var loaded: [TaskViewRow] = []
    @ObservationIgnored private var pending: [String: Pending] = [:]
    @ObservationIgnored private var context: TaskViewContext?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored var clock: () -> Date = Date.init

    public init(session: VaultSession) {
        self.session = session
        editor = TaskViewModel(session: session, kind: .today)
    }

    public func reload(now: Date? = nil) async {
        let date = now ?? clock()
        if session.recoverIndexIfReplaced() { return }
        guard let index = session.index else {
            if case .failed(let message) = session.indexState { loadFailure = message }
            return
        }
        guard let context = TaskViewContext(now: date, timeZone: .current) else { return }
        generation += 1
        let requested = generation
        var done = TaskQuery(view: .done)
        done.doneDays = 1
        let found: [IndexedTask]
        do {
            let today = try await index.tasks(TaskQuery(view: .today), context: context)
            let completed = try await index.tasks(done, context: context)
            found = (today + completed).flatMap(\.tasks)
        } catch {
            guard requested == generation, !session.recoverIndexIfReplaced() else { return }
            loadFailure = (error as NSError).localizedDescription
            return
        }
        guard requested == generation else { return }
        loadFailure = nil
        self.context = context
        // A locked note shows nothing of itself, its tasks included (docs/16). A task completed between the two
        // queries is in both: the later one holds.
        var seen: Set<String> = []
        loaded = found.reversed()
            .filter { !session.isLockedPath($0.notePath) && seen.insert($0.id).inserted }
            .reversed()
            .map { TaskViewRow($0, context: context) }
        isLoaded = true
        rebuild()
    }

    /// A click on the box: an open task becomes done, a done one open again. The list shows it at once.
    public func toggle(_ row: TaskViewRow) {
        guard let today = TaskDate(clock(), in: .current) else { return }
        let state: TaskState = row.task.state == .done ? .open : .done
        guard editor.apply(.setState(state, today: today), to: row) else {
            // The note changed under the list: read it again.
            Task { await reload() }
            return
        }
        // A repeating task gets its next occurrence as well; the index says how the list looks then.
        guard row.task.recurrence == nil else { return }
        var changed = row
        changed.task.setState(state, completedOn: today)
        changed.isOverdue = state == .open && (row.task.due.map { context?.isOverdue($0) ?? false } ?? false)
        let stale = (pending[row.id]?.stale ?? []).union([row.task.source])
        pending[row.id] = Pending(stale: stale, row: changed)
        rebuild()
    }

    /// A click on the text: opens the note of the task at its line.
    public func open(_ row: TaskViewRow) { editor.open(row) }

    private func rebuild() {
        guard let context else { return }
        let rows = loaded.map { row in
            guard let click = pending[row.id] else { return row }
            if row.task.source != click.row.task.source, click.stale.contains(row.task.source) { return click.row }
            // The index caught up, or the line was changed by somebody else.
            pending[row.id] = nil
            return row
        }
        list = MenuWindowTaskList(rows: rows, day: context.today)
    }
}
