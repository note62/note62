import Foundation
import IndexKit
import TasksKit

extension VaultSession {
    /// Opens a view of tasks (a click on a row of the sidebar) in a tab of its own; a tab that shows the view
    /// already is activated instead.
    @discardableResult
    public func showTaskView(_ kind: TaskViewKind) -> TaskViewModel {
        openInTab(.tasks(kind))
        return taskView ?? TaskViewModel(session: self, kind: kind)
    }

    /// Closes the tab of the view (back to the note of the tab next to it).
    public func closeTaskView() {
        if activeTab?.view != nil { closeActiveTab() } else { taskView = nil }
    }

    /// Tells the session whether a panel that lists the tags of tasks is on screen. The tags are read only then
    /// (when the panel opens, and after every change of the index while it stays open); a closed panel costs nothing.
    public func setTaskTagsShown(_ shown: Bool) {
        guard enrichmentJob.taskTagsShown != shown else { return }
        enrichmentJob.taskTagsShown = shown
        if shown { refreshTaskTags() }
    }

    /// Reads the tags of the open and in-progress tasks again, counted by the index (the same tasks as the views
    /// of the sidebar and the `tasks` blocks show: every open and in-progress task, with or without a date).
    func refreshTaskTags() {
        guard let index else { return }
        Task { [weak self] in
            guard let found = try? await index.taskTagCounts(excludingPathSuffix: LockedNoteName.suffix) else { return }
            let tags =
                found
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                .map { TaskTagCount(name: $0.name, count: $0.count) }
            guard let self, enrichmentJob.taskTagsShown, tags != taskTags else { return }
            taskTags = tags
        }
    }
}
