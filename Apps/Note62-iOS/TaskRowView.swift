import EditorKit
import SharedUI
import SwiftUI
import TasksKit

/// A task in a list: the marker of its state, the text, the due date, priority, tags and the note it is from.
struct TaskRowView: View {
    let row: TaskViewRow
    let model: TaskViewModel
    let open: (TaskViewRow) -> Void
    @Environment(\.themePalette) private var palette
    @Environment(\.dynamicTypeSize) private var textSize
    /// The date sheet is open; `customRecurrence` opens it with the recurrence editor ("Custom…" of Repeat).
    @State private var dateSheet = false
    @State private var customRecurrence = false

    private var task: TaskItem { row.task }
    private var isClosed: Bool { task.state == .done || task.state == .cancelled || task.state == .postponed }
    private var isStruck: Bool { task.state == .done || task.state == .cancelled }

    /// Swipe actions are drawn beside the row, not on the gradient behind it.
    private var page: ThemePalette { palette.scoped(to: .page) }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            TaskMarker(state: task.state, text: task.text) { model.toggle(row) }
            Button {
                open(row)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: task.text)
                        .strikethrough(isStruck)
                        .foregroundStyle(isClosed ? palette.muted : palette.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    details
                    noteLink
                }
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: task.text))
            .accessibilityValue(Text(verbatim: spokenDetails))
            .accessibilityHint(Text("Opens the note on the line of the task"))
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 14))
        // From the text: the inset of the row and the marker are before it.
        .rowLine(leading: 50)
        .rowContextMenu(title: task.text, icon: .tasks) { menu }
        .sheet(isPresented: $dateSheet) { sheet.onDialogPalette() }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if !isClosed {
                Button {
                    model.complete(row)
                } label: {
                    Label("task.state.done", icon: .check).foregroundStyle(page.background)
                }
                .tint(page.accent)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if !isClosed {
                Button {
                    model.postponeToTomorrow(row)
                } label: {
                    Label("Tomorrow", icon: .calendarClock).foregroundStyle(page.background)
                }
                .tint(page.text)
            }
        }
    }

    // MARK: The menu of the long press: due date, repeat, priority and states (docs/07)

    @ViewBuilder private var menu: some View {
        Button {
            openDateSheet(customRecurrence: false)
        } label: {
            Label("Change the due date…", icon: .calendar)
        }
        recurrenceMenu
        priorityMenu
        Divider()
        stateButton("Mark as Open", icon: .circle, state: .open)
        stateButton("Mark as In Progress", icon: .inProgress, state: .inProgress)
        stateButton("Mark as Postponed", icon: .history, state: .postponed)
        stateButton("Mark as Done", icon: .checkCircle, state: .done)
        stateButton("Mark as Cancelled", icon: .closeCircle, state: .cancelled)
    }

    private var priorityMenu: some View {
        Menu {
            Button("No Priority") { model.setPriority(nil, of: row) }
            Divider()
            ForEach([TaskPriority.high, .medium, .low], id: \.self) { priority in
                Toggle(
                    priority.token,
                    isOn: Binding(
                        get: { task.priority == priority }, set: { _ in model.setPriority(priority, of: row) }))
            }
        } label: {
            Label("Priority", icon: .flag)
        }
    }

    private func stateButton(_ title: LocalizedStringKey, icon: AppIcon, state: TaskState) -> some View {
        Button {
            model.setState(state, of: row)
        } label: {
            Label(title, icon: icon)
        }
        .disabled(task.state == state)
    }

    /// Don't Repeat, the quick choices, a repeat written by hand as one more checked entry, and "Custom…", which
    /// opens the date sheet with the recurrence editor; the same menu as on the Mac.
    private var recurrenceMenu: some View {
        let state = RecurrenceMenuState(task.recurrence)
        return Menu {
            Section { repeatToggle(.none, state) }
            Section {
                ForEach(RecurrenceQuickChoice.repeating, id: \.self) { repeatToggle($0, state) }
            }
            Section {
                if let written = state.handWritten {
                    Toggle(
                        RecurrenceLabel.text(for: written),
                        isOn: Binding(get: { true }, set: { _ in openDateSheet(customRecurrence: true) }))
                }
                Button(RecurrenceQuickChoice.custom.title) { openDateSheet(customRecurrence: true) }
            }
        } label: {
            Label("Repeat", icon: .recurrence)
        }
    }

    private func repeatToggle(_ choice: RecurrenceQuickChoice, _ state: RecurrenceMenuState) -> some View {
        Toggle(
            choice.title,
            isOn: Binding(
                get: { state.isChecked(choice) }, set: { _ in model.setRecurrence(choice.recurrence, of: row) }))
    }

    private func openDateSheet(customRecurrence: Bool) {
        self.customRecurrence = customRecurrence
        dateSheet = true
    }

    /// The date sheet of the task: a task without a due date starts on today.
    private var sheet: some View {
        let today = TaskDates.day(Date()) ?? task.due?.date ?? TaskDate(year: 1970, month: 1, day: 1)!
        let fromRepeatMenu = customRecurrence
        return DateSheet(
            value: DatePickerValue(
                date: task.due?.date ?? today, time: task.due?.time, recurrence: task.recurrence),
            allowsRecurrence: true, openEditor: fromRepeatMenu,
            colors: palette.onDialog().dateSheetColors,
            set: { value in model.setSchedule(value, of: row, fromRepeatMenu: fromRepeatMenu) },
            remove: task.due == nil ? nil : { model.setDue(nil, of: row) })
    }

    private var details: some View {
        // Side by side they do not fit at the accessibility sizes.
        let layout =
            textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            if let due = task.due {
                Text(verbatim: TaskDueText.text(due))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(
                        row.isOverdue ? palette.overdueChip?.label ?? palette.dangerText : palette.accentText
                    )
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: palette.chipRadius(4), style: .continuous)
                            .fill(
                                row.isOverdue
                                    ? palette.overdueChip?.fill ?? palette.danger.opacity(0.14) : palette.accentSoft))
            }
            if let priority = task.priority {
                Text(verbatim: priority.token).font(.footnote.weight(.semibold)).foregroundStyle(palette.priority)
            }
            ForEach(task.tags, id: \.self) { tag in
                Text(verbatim: "#\(tag)").font(.footnote).foregroundStyle(palette.tag)
            }
            if row.subtaskCount > 0 {
                Text(verbatim: CountText.ratio(row.completedSubtaskCount, of: row.subtaskCount))
                    .font(.footnote)
                    .foregroundStyle(palette.muted)
                    .monospacedDigit()
            }
        }
    }

    /// `Folder/Name` of the note on a line of its own, so that tags and the date never squeeze it out; when there is
    /// no room the folder gives way, the name stays.
    private var noteLink: some View {
        let link = row.noteLink
        return HStack(spacing: 0) {
            AppIconView(.note).padding(.trailing, 4)
            if textSize.isAccessibilitySize {
                Text(verbatim: link.fullPath)
            } else {
                // A folder that does not fit whole is left out: cut, it leaves a sliver before the name.
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: link.text).lineLimit(1)
                    Text(verbatim: link.name).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
        }
        .font(.footnote)
        .foregroundStyle(palette.muted)
        .accessibilityHidden(true)
    }

    /// What VoiceOver reads after the text: the due date, the priority and the note.
    private var spokenDetails: String {
        var parts: [String] = []
        if let due = task.due { parts.append(TaskDueText.text(due)) }
        if let priority = task.priority { parts.append(priority.token) }
        parts.append(row.noteLink.fullPath)
        return parts.joined(separator: ", ")
    }
}

/// The marker in front of a task, as in the preview: a rounded square, empty, half filled, filled with a check, or
/// with a minus (cancelled). The touch target is the size of a finger.
struct TaskMarker: View {
    let state: TaskState
    /// The text of the task, for VoiceOver.
    let text: String
    let action: () -> Void
    @Environment(\.themePalette) private var palette
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 20

    var body: some View {
        let square = RoundedRectangle(cornerRadius: 5, style: .continuous)
        Button(action: action) {
            ZStack {
                switch state {
                case .open:
                    square.strokeBorder(palette.checkboxBorder, lineWidth: 1.5)
                case .inProgress:
                    square.strokeBorder(palette.checkboxDone?.fill ?? palette.accent, lineWidth: 1.5)
                    square
                        .fill(palette.checkboxDone?.fill ?? palette.accent)
                        .mask(alignment: .leading) { Rectangle().frame(width: side / 2) }
                case .done:
                    square.fill(palette.checkboxDone?.fill ?? palette.accent)
                    AppIconView(.check, size: 14.5)
                        .foregroundStyle(palette.checkboxDone?.label ?? palette.background)
                case .cancelled:
                    square.strokeBorder(palette.checkboxBorder, lineWidth: 1.5)
                    Rectangle().fill(palette.checkboxBorder).frame(width: side / 2, height: 1.5)
                case .postponed:
                    square.strokeBorder(palette.checkboxBorder, lineWidth: 1.5)
                    Text(verbatim: "~").font(.footnote.weight(.bold))
                        .foregroundStyle(palette.checkboxBorder)
                }
            }
            .frame(width: side, height: side)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isClosed ? Text("Reopen: \(text)") : Text("Complete: \(text)"))
        .accessibilityValue(Text(stateLabel))
    }

    private var isClosed: Bool { state == .done || state == .cancelled || state == .postponed }

    private var stateLabel: LocalizedStringKey {
        switch state {
        case .open: "Task open"
        case .inProgress: "Task in progress"
        case .done: "Task done"
        case .cancelled: "Task cancelled"
        case .postponed: "Task postponed"
        }
    }
}
