import EditorKit
import SharedUI
import SwiftUI
import TasksKit

extension EnvironmentValues {
    /// Called when a link in the text of a task opened a note: the place shows it as it shows the note of a task.
    @Entry var taskLinkOpenedNote: () -> Void = {}
}

/// A task in a list: the marker of its state, the text with its links, and under it one line with the due date, the
/// priority, the tags and the note it is from.
struct TaskRowView: View {
    let row: TaskViewRow
    let model: TaskViewModel
    let open: (TaskViewRow) -> Void
    @Environment(\.themePalette) private var palette
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.listsBesideNote) private var besideNote
    @Environment(\.taskLinkOpenedNote) private var linkOpenedNote
    @Environment(\.openURL) private var openURL
    /// The least the note keeps beside long tags: the icon and a short name.
    @ScaledMetric(relativeTo: .footnote) private var shortNoteWidth: CGFloat = 80
    /// The date sheet is open; `customRecurrence` opens it with the recurrence editor ("Custom…" of Repeat).
    @State private var dateSheet = false
    @State private var customRecurrence = false

    private var task: TaskItem { row.task }
    private var isClosed: Bool { task.state == .done || task.state == .cancelled || task.state == .postponed }
    private var isStruck: Bool { task.state == .done || task.state == .cancelled }

    /// Swipe actions are drawn beside the row, not on the gradient behind it.
    private var page: ThemePalette { palette.scoped(to: .page) }

    var body: some View {
        let parts = model.textParts(of: row)
        let spoken = parts.spokenText
        HStack(alignment: .top, spacing: 0) {
            TaskMarker(state: task.state, text: spoken) { model.toggle(row) }
            Button {
                open(row)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    TaskLinkText(parts, linkColor: palette.accentText)
                        .strikethrough(isStruck)
                        .foregroundStyle(isClosed ? palette.muted : palette.text)
                        .lineLimitForTextSize(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    details
                }
                // As high as all the lines: the large sizes would cut some of them.
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: spoken))
            .accessibilityValue(Text(verbatim: spokenDetails))
            .accessibilityHint(Text("Opens the note on the line of the task"))
            .accessibilityActions {
                if row.offersTomorrow { Button("Tomorrow") { model.postponeToTomorrow(row) } }
                ForEach(parts.linkIndices, id: \.self) { index in
                    Button("Open \(parts[index].text)") { open(parts[index]) }
                }
            }
            // Over the button of the row, not in it: a tap on a link opens the link, a tap beside it the note.
            .taskLinkButtons { index in if parts.indices.contains(index) { open(parts[index]) } }
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 14))
        // From the text: the inset of the row and the marker are before it.
        .rowLine(leading: 50)
        .rowContextMenu(title: spoken, icon: .tasks) { menu }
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
            if row.offersTomorrow {
                Button {
                    model.postponeToTomorrow(row)
                } label: {
                    Label("Tomorrow", icon: .calendarClock).foregroundStyle(page.background)
                }
                .tint(page.text)
            }
        }
    }

    /// Opens what a link of the text points to.
    private func open(_ part: TaskTextPart) {
        if let url = part.url {
            openURL(url)
        } else if let link = part.link, model.openLinkFromList(link, of: row, besideList: besideNote) {
            linkOpenedNote()
        }
    }

    // MARK: The menu of the long press: tomorrow, due date, repeat, priority and states (docs/07)

    @ViewBuilder private var menu: some View {
        if row.offersTomorrow {
            Button {
                model.postponeToTomorrow(row)
            } label: {
                Label("Tomorrow", icon: .calendarClock)
            }
        }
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

    /// The line under the text. Without room the note is shortened first, then the tags from the last one; the date
    /// and the priority stay whole.
    private var details: some View {
        // Side by side they do not fit at the accessibility sizes.
        let layout =
            textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            if let due = task.due {
                Text(verbatim: TaskDueText.text(due))
                    .font(.footnote.weight(.medium))
                    .lineLimitForTextSize()
                    .foregroundStyle(
                        row.isOverdue ? palette.overdueChip?.label ?? palette.dangerText : palette.accentText
                    )
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(
                        palette.chipRect(4)
                            .fill(
                                row.isOverdue
                                    ? palette.overdueChip?.fill ?? palette.danger.opacity(0.14) : palette.accentSoft)
                    )
                    .layoutPriority(2)
            }
            if let priority = task.priority {
                Text(verbatim: priority.token).font(.footnote.weight(.semibold)).foregroundStyle(palette.priority)
                    .layoutPriority(2)
            }
            if !task.tags.isEmpty {
                // One text, so that the tags are cut from the end.
                Text(verbatim: task.tags.map { "#\($0)" }.joined(separator: "  "))
                    .font(.footnote)
                    .foregroundStyle(palette.tag)
                    .lineLimitForTextSize()
                    .layoutPriority(1)
            }
            if row.subtaskCount > 0 {
                Text(verbatim: CountText.ratio(row.completedSubtaskCount, of: row.subtaskCount))
                    .font(.footnote)
                    .foregroundStyle(palette.muted)
                    .monospacedDigit()
                    .layoutPriority(2)
            }
            noteLink
        }
    }

    /// `Folder/Name` of the note; when there is no room the folder gives way, then the name is shortened.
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
        }
        .font(.footnote)
        .foregroundStyle(palette.muted)
        .frame(minWidth: shortNoteWidth, maxWidth: .infinity, alignment: .leading)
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
    /// From the top of the row to the square, which is beside the first line of the text.
    @ScaledMetric(relativeTo: .body) private var top: CGFloat = 8

    var body: some View {
        let square = RoundedRectangle.checkBox(5)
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
            .padding(.top, top)
            .frame(minWidth: 44, minHeight: 44, alignment: .top)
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
