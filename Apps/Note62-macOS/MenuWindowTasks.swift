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
    @Environment(\.menuBox) private var box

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
                model: desk, vaultID: session.vault.id, chrome: box, close: actions.close,
                openNote: actions.openTaskNote,
                closesOnReturn: state.layout.closesAfterAdding, focusRequest: state.taskFocusRequest,
                onAdded: { added = AddedTask(path: $0, line: $1) }
            )
            .environment(\.chrome, box)
            .background(box.areaBackground, in: chrome.rect(8))
            if let failure = tasks.failure { failureLine(failure) }
            if showsList { list }
        }
        .padding(.horizontal, 16).padding(.top, showsList ? 8 : 12).padding(.bottom, 12)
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
        HStack(spacing: 8) {
            Text("Today").textCase(.uppercase).chromeFont(11.5, .semibold).foregroundStyle(chrome.menuWindowHeading)
                .accessibilityAddTraits(.isHeader)
            if tasks.list.totalCount > 0 {
                Text("\(tasks.list.doneCount) of \(tasks.list.totalCount) done").chromeFont(12)
                    .foregroundStyle(chrome.muted)
            }
            Spacer()
            AppIconButton(.tasks, label: "Show Today’s Tasks") { actions.showTodayTasks(session) }
        }
        .frame(height: 28)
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
        if let failure = tasks.loadFailure {
            Text(verbatim: failure).chromeFont(12).foregroundStyle(chrome.dangerText)
        }
        if !rows.isEmpty {
            // Scrolls when the window does not fit on the screen; the rest of the window stays.
            let natural = CGFloat(rows.count) * Self.rowHeight
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        MenuWindowTaskRow(
                            row: row, parts: session.textParts(of: row), isHighlighted: added?.matches(row) == true,
                            toggle: { tasks.toggle(row) }, open: { actions.openTask(row, nil, session) },
                            openLink: { actions.openLink($0, of: row, in: session) }
                        )
                        .frame(height: Self.rowHeight)
                    }
                }
            }
            .frame(height: min(natural, state.listLimit))
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { state.listHeight = $0 }
            .onDisappear { state.listHeight = 0 }
        }
    }
}

extension View {
    /// The links of `TaskLinkText` in the button of a row: a click on one opens it, a click beside it is for the
    /// button. VoiceOver has them as actions of the button.
    func menuWindowTaskLinks(_ parts: [TaskTextPart], open: @escaping (TaskTextPart) -> Void) -> some View {
        accessibilityActions {
            ForEach(parts.linkIndices, id: \.self) { index in
                Button("Open \(parts[index].text)") { open(parts[index]) }
            }
        }
        .taskLinkButtons(lettersOnly: true) { index in if parts.indices.contains(index) { open(parts[index]) } }
        .help(Text(verbatim: parts.spokenText))
    }
}

/// The task just written: the note and the text of its line.
private struct AddedTask: Equatable {
    var path: String
    var line: String

    func matches(_ row: TaskViewRow) -> Bool { row.notePath == path && row.task.source.contains(line) }
}

/// A square check box, the text (a click opens the note, or the link it is on) and when the task is due.
private struct MenuWindowTaskRow: View {
    let row: TaskViewRow
    let parts: [TaskTextPart]
    let isHighlighted: Bool
    let toggle: () -> Void
    let open: () -> Void
    let openLink: (TaskTextPart) -> Void
    @Environment(\.chrome) private var chrome

    private var isDone: Bool { row.task.state == .done }

    var body: some View {
        HStack(spacing: 10) {
            TaskCircle(state: row.task.state, label: stateLabel, action: toggle)
            Button(action: open) {
                TaskLinkText(parts, linkColor: chrome.accentText, underlined: false)
                    .strikethrough(isDone)
                    .chromeFont(13)
                    .foregroundStyle(isDone ? chrome.muted : chrome.text)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .menuWindowTaskLinks(parts, open: openLink)
            if let due {
                let chip = row.isOverdue ? chrome.overdueChip : nil
                Text(verbatim: due).chromeFont(12)
                    .foregroundStyle(chip?.label ?? (row.isOverdue ? chrome.dangerText : chrome.muted))
                    .padding(.horizontal, chip == nil ? 0 : 6)
                    .background(chrome.chipRect(4).fill(chip?.fill ?? .clear))
            }
        }
        .background(chrome.rect(6).fill(isHighlighted ? chrome.accentSoft : .clear))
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
