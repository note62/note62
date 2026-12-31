import SharedUI
import SwiftUI

/// The numbers of the tasks of the vault in the status bar while a view of tasks is open (docs/09): the open ones,
/// due today, overdue (in the colour of danger, only when there are some), with a high priority and done. They are
/// the numbers of the sidebar (`VaultSession.taskCounts`, counted by the index, no note is read) and a click opens
/// the view that lists them. Nothing until the index is ready.
struct TaskStatisticsItems: View {
    let session: VaultSession
    let fit: StatusBarFit

    var body: some View {
        if session.index != nil {
            let counts = session.taskCounts
            if fit.shows(.openTasks) {
                item("Show the open tasks", .byArea) { Text("\(counts.byArea) open") }
            }
            if fit.shows(.todayTasks) {
                item("Show the tasks due today", .today) { Text("\(counts.today) today") }
            }
            if counts.overdue > 0 {
                item("Show the overdue tasks", .overdue) {
                    OverdueBadge { Text("\(counts.overdue) overdue") }
                }
            }
            if fit.shows(.notableTasks) {
                item("Show the tasks by priority", .byPriority) { Text("\(counts.highPriority) high priority") }
            }
            if fit.shows(.doneTasks) {
                item("Show the done tasks", .done) { Text("\(counts.done) done") }
            }
        }
    }

    private func item<Content: View>(
        _ help: LocalizedStringKey, _ kind: TaskViewKind, @ViewBuilder label: @escaping () -> Content
    ) -> some View {
        StatusItemButton(help: help, action: { session.showTaskView(kind) }, label: label)
    }
}

/// The numbers of the tags of the vault in the status bar while the Tags section is open (docs/09): the tags, the
/// notes with a tag, the most used tag (a click shows its notes) and the tags with open tasks. They come from the
/// rows of the list of tags (`TagStatistics`), counted off the main thread and read again with every change of the
/// index. Nothing until the index is ready, and nothing in a vault without tags.
struct TagStatisticsItems: View {
    let statistics: TagStatistics
    let fit: StatusBarFit
    let openTag: (String) -> Void

    var body: some View {
        if fit.shows(.tags) { Text("\(statistics.tagCount) tags") }
        if fit.shows(.taggedNotes) { Text("\(statistics.taggedNoteCount) notes with tags") }
        if let top = statistics.mostUsed, fit.shows(.mostUsedTag) {
            StatusItemButton(
                help: "Show the notes with the most used tag", action: { openTag(top.name) },
                label: { WidthLimit(220) { Text("most used #\(top.name) (\(top.noteCount))").truncationMode(.middle) } }
            )
        }
        if fit.shows(.tagsWithTasks) { Text("\(statistics.tagsWithOpenTasks) tags with tasks") }
    }
}

/// Reads those numbers while the bar shows them.
struct TagStatisticsLoader: View {
    let session: VaultSession
    @Binding var statistics: TagStatistics?

    /// What a new reading depends on: the index and the tags of open tasks (which the session reads while this is
    /// on screen).
    private struct Key: Hashable {
        let revision: Int
        let ready: Bool
        let taskTags: [TaskTagCount]
    }

    var body: some View {
        Color.clear
            // The index counts the tags of tasks only while a panel that lists them is on screen.
            .onAppear { session.taskTagsDidAppear() }
            .onDisappear { session.taskTagsDidDisappear() }
            .task(id: Key(revision: session.indexRevision, ready: session.index != nil, taskTags: session.taskTags)) {
                let found = await session.tagStatistics()
                guard !Task.isCancelled else { return }
                statistics = found
            }
    }
}
