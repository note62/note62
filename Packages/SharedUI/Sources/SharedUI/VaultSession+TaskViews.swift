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

    /// A panel that lists the tags of tasks came on screen. The tags are read then, and after every change of the
    /// index while at least one such panel stays on screen; with none on screen reading them costs nothing.
    public func taskTagsDidAppear() {
        enrichmentJob.taskTagsViewers += 1
        if enrichmentJob.taskTagsViewers == 1 { refreshTaskTags() }
    }

    /// The panel that called ``taskTagsDidAppear()`` left the screen.
    public func taskTagsDidDisappear() {
        enrichmentJob.taskTagsViewers = max(enrichmentJob.taskTagsViewers - 1, 0)
    }

    /// Reads the tags of the open and in-progress tasks again, counted by the index (the same tasks as the views
    /// of the sidebar and the `tasks` blocks show: every open and in-progress task, with or without a date).
    func refreshTaskTags() {
        guard let index else { return }
        // Reads that overlap may end in any order: an older answer never replaces a newer one.
        enrichmentJob.taskTagsGeneration += 1
        let generation = enrichmentJob.taskTagsGeneration
        Task { [weak self] in
            guard let found = try? await index.taskTagCounts(excludingPathSuffix: LockedNoteName.suffix) else { return }
            let tags =
                found
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                .map { TaskTagCount(name: $0.name, count: $0.count) }
            guard let self, enrichmentJob.taskTagsShown, generation > enrichmentJob.taskTagsApplied else { return }
            enrichmentJob.taskTagsApplied = generation
            guard tags != taskTags else { return }
            taskTags = tags
        }
    }
}
