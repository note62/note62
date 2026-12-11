import Foundation
import IndexKit
import TasksKit

extension VaultSession {
    /// Shows a view of tasks in the middle column (a click on a row of the sidebar). The view keeps being the
    /// same model when another one is picked, so the column does not flicker; opening a note shows the note again.
    @discardableResult
    public func showTaskView(_ kind: TaskViewKind) -> TaskViewModel {
        if let taskView {
            taskView.select(kind)
            return taskView
        }
        let model = TaskViewModel(session: self, kind: kind)
        openView = nil
        taskView = model
        return model
    }

    /// Goes back to the note.
    public func closeTaskView() {
        taskView = nil
    }

    /// Reads the tags of the open and in-progress tasks again (with the counts, after every change of the index
    /// and of the day). The tasks come from the same views as the sidebar and the `tasks` blocks: everything up
    /// to today, everything after today, the ones without a date and the ones in progress.
    func refreshTaskTags(now: Date = Date()) {
        guard let index, let context = TaskViewContext(now: now, timeZone: .current) else { return }
        Task { [weak self] in
            var later = TaskQuery(view: .upcoming)
            // The window reaches past the last day of the calendar, where it is cut.
            later.upcomingDays = 4_000_000
            let queries = [TaskQuery(view: .today), later, TaskQuery(view: .noDate), TaskQuery(view: .inProgress)]
            var seen: Set<String> = []
            var counts: [String: Int] = [:]
            for query in queries {
                guard let groups = try? await index.tasks(query, context: context) else { return }
                for task in groups.flatMap(\.tasks) where seen.insert(task.id).inserted {
                    guard let self, !self.isLockedPath(task.notePath) else { continue }
                    for tag in Set(task.task.tags) { counts[tag, default: 0] += 1 }
                }
            }
            let tags =
                counts
                .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
                .map { TaskTagCount(name: $0.key, count: $0.value) }
            guard let self, tags != taskTags else { return }
            taskTags = tags
        }
    }
}
