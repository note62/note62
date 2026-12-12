import Foundation
import TasksKit

/// Starts a timer: calls the action after the delay (in seconds) on the main actor and returns a function that
/// cancels it. Injected into ``TaskViewModel`` so that tests drive the time themselves.
public typealias TaskRemovalScheduler = @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void

/// A task completed in a view that stays in it for a while (docs/07, "Pohledy"): the row is shown as done, so the
/// click is confirmed and can be taken back, and leaves later.
struct LingeringTask {
    /// The row as it was before the click, with its place in the view.
    var original: TaskViewRow
    var group: TaskGroupKind
    var sectionIndex: Int
    var rowIndex: Int
    /// The row as it is shown: done, or (after a second click) the original one.
    var shown: TaskViewRow
    var isReverted = false
    var cancel: () -> Void
}

extension TaskViewModel {
    /// How long a completed task stays in the view.
    public static let lingerDelay: TimeInterval = 5

    static let defaultScheduler: TaskRemovalScheduler = { delay, action in
        let task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { action() }
        }
        return { task.cancel() }
    }

    /// Whether the view holds completed tasks that have not left it yet.
    public var hasPendingRemovals: Bool { lingering.values.contains { !$0.isReverted } }

    /// Whether the view holds any row for a task that was completed or reopened here.
    var hasLingeringRows: Bool { !lingering.isEmpty }

    /// Removes the completed tasks that are still shown at once: the view lost focus (another view or note, the
    /// window went to the background).
    public func flushPendingRemovals() {
        guard !lingering.isEmpty else { return }
        // Only the tasks that the note still holds as done leave (one that was reopened elsewhere stays).
        departed.formUnion(
            lingering.filter { _, entry in
                !entry.isReverted
                    && session.noteHoldsTask(inNote: entry.shown.notePath, source: entry.shown.task.source)
            }.keys)
        cancelLingering()
        rebuild()
    }

    /// Forgets the completed tasks and what is hidden (another view is shown).
    func dropLingering() {
        departed = []
        cancelLingering()
    }

    private func cancelLingering() {
        for entry in lingering.values { entry.cancel() }
        lingering = [:]
    }

    func startLingering(_ row: TaskViewRow, completedOn day: TaskDate) {
        guard let group = sections.first(where: { $0.rows.contains { $0.id == row.id } }),
            let sectionIndex = sections.firstIndex(of: group),
            let rowIndex = group.rows.firstIndex(where: { $0.id == row.id })
        else { return }
        var done = row
        done.task.setState(.done, completedOn: day)
        done.isOverdue = false
        let id = row.id
        lingering[id] = LingeringTask(
            original: row, group: group.kind, sectionIndex: sectionIndex, rowIndex: rowIndex, shown: done,
            cancel: scheduler(Self.lingerDelay) { [weak self] in self?.expire(id) })
        rebuild()
    }

    /// The task leaves the view.
    func expire(_ id: String) {
        guard let entry = lingering.removeValue(forKey: id) else { return }
        // A task that someone else reopened (sync, another editor) meanwhile is not on its way out: the index shows
        // it open for good, so it must not be hidden until the view is left.
        let stillDone = session.noteHoldsTask(inNote: entry.shown.notePath, source: entry.shown.task.source)
        if !entry.isReverted, stillDone { departed.insert(id) }
        rebuild()
    }

    /// A second click on a task that was completed meanwhile: it is opened again and stays where it is.
    func revertLingering(_ id: String) {
        guard var entry = lingering[id] else { return }
        entry.cancel()
        // The click on a reopened task completes it again.
        if entry.isReverted {
            lingering[id] = nil
            toggle(entry.original)
            return
        }
        // Back to the state before the click (open or in progress), so that the file and the row agree.
        guard let day = TaskDate(clock(), in: .current),
            apply(.setState(entry.original.task.state, today: day), to: entry.shown, keepsLingering: true)
        else {
            lingering[id] = nil
            rebuild()
            return
        }
        entry.isReverted = true
        entry.shown = entry.original
        entry.cancel = {}
        lingering[id] = entry
        rebuild()
    }

    /// The rows of the lingering tasks replace the ones the index gave (which may not follow the file yet) or are
    /// put back where they were.
    func mergingLingering(into built: [TaskViewSection]) -> [TaskViewSection] {
        guard !lingering.isEmpty else { return built }
        var result = built
        var present: Set<String> = []
        for index in result.indices {
            result[index].rows = result[index].rows.map { row in
                present.insert(row.id)
                return lingering[row.id]?.shown ?? row
            }
        }
        // Only the rows that the filters let through, and in the order of their places (not of the clicks).
        let passes = Self.matcher(folder: folder, tag: tagFilter, priority: priority)
        let absent = lingering.values.filter {
            !present.contains($0.shown.id) && passes($0.shown.notePath, $0.shown.task)
        }
        let ordered = absent.sorted { ($0.sectionIndex, $0.rowIndex) < ($1.sectionIndex, $1.rowIndex) }
        for entry in ordered {
            if grouping != nil {
                // A grouped view holds the task in the section of its folder, area or project (and not at all when
                // that section is gone).
                if let index = groupedSectionIndex(for: entry.shown, in: result) {
                    result[index].rows.insert(entry.shown, at: min(entry.rowIndex, result[index].rows.count))
                }
            } else if let index = result.firstIndex(where: { $0.kind == entry.group }) {
                result[index].rows.insert(entry.shown, at: min(entry.rowIndex, result[index].rows.count))
            } else {
                let section = TaskViewSection(kind: entry.group, rows: [entry.shown])
                result.insert(section, at: min(entry.sectionIndex, result.count))
            }
        }
        return result
    }
}
