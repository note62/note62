import SharedUI
import SwiftUI
import TasksKit
import VaultKit

/// "Today" of the window under the icon (issue #1303): the field of a new task and under it the overdue tasks, those
/// of today and those completed today. With `showsList` off only the field is there.
struct MenuWindowTasks: View {
    let session: VaultSession
    let desk: CaptureDeskModel
    let state: MenuWindowState
    let actions: MenuWindowActions
    @State private var tasks: MenuWindowTasksModel
    /// The task added last, highlighted for a moment.
    @State private var added: AddedTask?
    @Environment(\.chrome) private var chrome

    init(session: VaultSession, desk: CaptureDeskModel, state: MenuWindowState, actions: MenuWindowActions) {
        self.session = session
        self.desk = desk
        self.state = state
        self.actions = actions
        _tasks = State(initialValue: MenuWindowTasksModel(session: session))
    }

    private var showsList: Bool { !(state.layout.isAlone && state.layout.parts == [.tasks]) }
    private static let rowHeight: CGFloat = 30

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsList { heading }
            QuickTaskView(
                model: desk, vaultID: session.vault.id, chrome: chrome, close: actions.close,
                openNote: actions.openTaskNote,
                closesOnReturn: state.layout.closesAfterAdding, focusRequest: state.taskFocusRequest,
                onAdded: { added = AddedTask(path: $0, line: $1) }
            )
            .background(chrome.chrome, in: RoundedRectangle(cornerRadius: 8))
            if let failure = tasks.failure { failureLine(failure) }
            if showsList { list }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .task(id: [session.indexRevision, session.dayRevision]) { await tasks.reload() }
        .onChange(of: session.indexState) { Task { await tasks.reload() } }
        .task(id: added) {
            guard added != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            added = nil
        }
    }

    private var heading: some View {
        HStack {
            Text("Today").textCase(.uppercase).chromeFont(11.5, .semibold).accessibilityAddTraits(.isHeader)
            Spacer()
            if tasks.list.totalCount > 0 {
                Text("\(tasks.list.doneCount) of \(tasks.list.totalCount) done").chromeFont(12)
            }
        }
        .foregroundStyle(chrome.muted)
    }

    private func failureLine(_ failure: TaskEditFailure) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: TaskEditFailureText.message(failure)).chromeFont(12).foregroundStyle(chrome.dangerText)
                .frame(maxWidth: .infinity, alignment: .leading)
            AppIconButton(.close, label: "Dismiss", size: .small) { tasks.dismissFailure() }
        }
    }

    @ViewBuilder private var list: some View {
        let rows = tasks.list.rows
        let more = tasks.list.moreCount
        if let failure = tasks.loadFailure {
            Text(verbatim: failure).chromeFont(12).foregroundStyle(chrome.dangerText)
        }
        if !rows.isEmpty {
            // Scrolls when the window does not fit on the screen; the rest of the window stays.
            let natural = CGFloat(rows.count + (more > 0 ? 1 : 0)) * Self.rowHeight
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        MenuWindowTaskRow(
                            row: row, isHighlighted: added?.matches(row) == true,
                            toggle: { tasks.toggle(row) }, open: { actions.openTask(row, session) }
                        )
                        .frame(height: Self.rowHeight)
                    }
                    if more > 0 {
                        Button {
                            actions.showTodayTasks(session)
                        } label: {
                            Text("\(more) more in the app").chromeFont(12).foregroundStyle(chrome.accentText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .frame(height: Self.rowHeight)
                    }
                }
            }
            .frame(height: min(natural, state.listLimit))
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { state.listHeight = $0 }
        }
    }
}

/// The task just written: the note and the text of its line.
private struct AddedTask: Equatable {
    var path: String
    var line: String

    func matches(_ row: TaskViewRow) -> Bool { row.notePath == path && row.task.source.contains(line) }
}

/// A square check box, the text (a click opens the note) and when the task is due.
private struct MenuWindowTaskRow: View {
    let row: TaskViewRow
    let isHighlighted: Bool
    let toggle: () -> Void
    let open: () -> Void
    @Environment(\.chrome) private var chrome

    private var isDone: Bool { row.task.state == .done }

    var body: some View {
        HStack(spacing: 10) {
            TaskCircle(state: row.task.state, label: stateLabel, action: toggle)
            Button(action: open) {
                Text(verbatim: row.task.text)
                    .strikethrough(isDone)
                    .chromeFont(13)
                    .foregroundStyle(isDone ? chrome.muted : chrome.text)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(Text(verbatim: row.task.text))
            if let due {
                Text(verbatim: due).chromeFont(12)
                    .foregroundStyle(row.isOverdue ? chrome.dangerText : chrome.muted)
            }
        }
        .background(RoundedRectangle(cornerRadius: 6).fill(isHighlighted ? chrome.accentSoft : .clear))
    }

    private var stateLabel: LocalizedStringKey {
        switch row.task.state {
        case .done: "Task done"
        case .inProgress: "Task in progress"
        default: "Task open"
        }
    }

    /// The time of a task of today, else "today", "yesterday" or the date; nothing for a done one.
    private var due: String? {
        guard !isDone, let due = row.task.due else { return nil }
        if due.date == TaskDates.day(Date()) {
            return due.time?.description ?? String(localized: "today")
        }
        if due.time == nil, due.date == TaskDates.day(Date(timeIntervalSinceNow: -86_400)) {
            return String(localized: "yesterday")
        }
        return QuickTaskFormat.dueLabel(due)
    }
}
