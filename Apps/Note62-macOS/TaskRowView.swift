import SharedUI
import SwiftUI
import TasksKit

/// A task in a view (docs/07): the circle of its state, the text (a double click edits it), the due date, the
/// priority, the tags, and the note it is from. A click on the note opens it on the line of the task.
struct TaskRowView: View {
    let row: TaskViewRow
    let model: TaskViewModel
    @Environment(\.chrome) private var chrome
    @State private var hovering = false
    @State private var editing = false
    @State private var draft = ""
    @State private var datePopover = false
    @FocusState private var fieldFocused: Bool

    private var task: TaskItem { row.task }
    private var isClosed: Bool { task.state == .done || task.state == .cancelled }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            TaskCircle(state: task.state, label: stateLabel) { model.toggle(row) }
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 5) {
                textLine
                details
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? chrome.hover : .clear))
        .padding(.horizontal, -8)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { menu }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: task.text))
        .accessibilityValue(accessibilityValue)
    }

    // MARK: Parts

    @ViewBuilder private var textLine: some View {
        if editing {
            TextField("Task", text: $draft)
                .textFieldStyle(.plain)
                .chromeFont(13.5)
                .focused($fieldFocused)
                .onSubmit(commitText)
                .onExitCommand { editing = false }
                .onChange(of: fieldFocused) { _, focused in if !focused, editing { commitText() } }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).strokeBorder(chrome.accent, lineWidth: 1.5))
        } else {
            Text(verbatim: task.text)
                .chromeFont(13.5)
                .strikethrough(isClosed)
                .foregroundStyle(isClosed ? chrome.muted : chrome.text)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(count: 2, perform: beginEditing)
        }
    }

    private var details: some View {
        HStack(spacing: 8) {
            dueButton
            priorityMenu
            ForEach(task.tags, id: \.self) { tag in
                Text(verbatim: "#\(tag)").chromeFont(12).foregroundStyle(chrome.tag)
            }
            if let repeatText {
                Label {
                    Text(verbatim: repeatText)
                } icon: {
                    Image(systemName: "repeat")
                }
                .chromeFont(12)
                .foregroundStyle(chrome.muted)
            }
            if row.subtaskCount > 0 {
                Text(verbatim: "\(row.completedSubtaskCount)/\(row.subtaskCount)")
                    .chromeFont(12)
                    .foregroundStyle(chrome.muted)
                    .monospacedDigit()
                    .help(Text("Subtasks done"))
            }
            Spacer(minLength: 0)
            NoteLink(name: row.noteName) { model.open(row) }
        }
        .frame(minHeight: 22)
    }

    /// The due date as a chip of the design (soft accent, red when overdue); without a date a calendar button
    /// appears while the pointer is over the row.
    @ViewBuilder private var dueButton: some View {
        Button {
            datePopover = true
        } label: {
            if let due = task.due {
                Text(verbatim: TaskDueText.text(due))
                    .chromeFont(12, .medium)
                    .foregroundStyle(row.isOverdue ? chrome.dangerText : chrome.accentText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 5).fill(
                            row.isOverdue ? chrome.danger.opacity(0.14) : chrome.accentSoft))
            } else {
                Image(systemName: "calendar")
                    .chromeFont(12)
                    .foregroundStyle(chrome.muted)
                    .opacity(hovering || datePopover ? 1 : 0)
                    .padding(.horizontal, 4)
            }
        }
        .buttonStyle(.plain)
        .help(Text("Change the due date"))
        .accessibilityLabel(task.due == nil ? Text("Set a due date") : Text("Change the due date"))
        .popover(isPresented: $datePopover, arrowEdge: .bottom) {
            DuePopover(due: task.due) { due in
                datePopover = false
                model.setDue(due, of: row)
            }
        }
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
            if let priority = task.priority {
                Text(verbatim: priority.token).chromeFont(12.5, .semibold).foregroundStyle(chrome.priority)
            } else {
                Image(systemName: "flag")
                    .chromeFont(12)
                    .foregroundStyle(chrome.muted)
                    .opacity(hovering ? 1 : 0)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help(Text("Change the priority"))
        .accessibilityLabel(Text("Priority"))
    }

    @ViewBuilder private var menu: some View {
        Button("Edit Text", action: beginEditing)
        Button("Change the due date…") { datePopover = true }
        Divider()
        Button("Mark as Open") { model.setState(.open, of: row) }.disabled(task.state == .open)
        Button("Mark as In Progress") { model.setState(.inProgress, of: row) }.disabled(task.state == .inProgress)
        Button("Mark as Done") { model.setState(.done, of: row) }.disabled(task.state == .done)
        Button("Mark as Cancelled") { model.setState(.cancelled, of: row) }.disabled(task.state == .cancelled)
        Divider()
        Button("Open Note") { model.open(row) }
    }

    // MARK: Editing the text

    private func beginEditing() {
        draft = task.text
        editing = true
        fieldFocused = true
    }

    private func commitText() {
        editing = false
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != task.text else { return }
        model.setText(text, of: row)
    }

    // MARK: Text

    private var repeatText: String? {
        switch task.recurrence {
        case .interval(let count, let unit)?:
            "every " + (count == 1 ? "" : "\(count) ") + unit.rawValue + (count == 1 ? "" : "s")
        case .weekdays(let days)?: "every " + days.map(\.rawValue).joined(separator: ",")
        case nil: nil
        }
    }

    private var stateLabel: LocalizedStringKey {
        switch task.state {
        case .open: "Task open"
        case .inProgress: "Task in progress"
        case .done: "Task done"
        case .cancelled: "Task cancelled"
        }
    }

    private var accessibilityValue: Text {
        var parts: [String] = []
        if let due = task.due { parts.append(TaskDueText.text(due)) }
        if let priority = task.priority { parts.append(priority.token) }
        parts.append(row.noteName)
        return Text(verbatim: parts.joined(separator: ", "))
    }
}

/// The marker in front of a task, as in the preview: a rounded square, empty, half filled, filled with a check, or
/// with a minus (cancelled).
struct TaskCircle: View {
    let state: TaskState
    let label: LocalizedStringKey
    let action: () -> Void
    @Environment(\.chrome) private var chrome

    private static let corner: CGFloat = 4

    var body: some View {
        let square = RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
        Button(action: action) {
            ZStack {
                switch state {
                case .open:
                    square.strokeBorder(chrome.faint, lineWidth: 1.5)
                case .inProgress:
                    square.strokeBorder(chrome.accent, lineWidth: 1.5)
                    square
                        .fill(chrome.accent)
                        .mask(alignment: .leading) { Rectangle().frame(width: 8) }
                case .done:
                    square.fill(chrome.accent)
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                case .cancelled:
                    square.strokeBorder(chrome.faint, lineWidth: 1.5)
                    Rectangle().fill(chrome.faint).frame(width: 8, height: 1.5)
                }
            }
            .frame(width: 16, height: 16)
            .padding(1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }
}

/// The name of the note a task is from; a click opens the note on the line of the task.
private struct NoteLink: View {
    let name: String
    let action: () -> Void
    @Environment(\.chrome) private var chrome
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "doc.text").chromeFont(10.5)
                Text(verbatim: name).lineLimit(1).truncationMode(.middle)
            }
            .chromeFont(12)
            .foregroundStyle(hovering ? chrome.accentText : chrome.muted)
            .underline(hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(Text("Open the note on the line of the task"))
        .accessibilityLabel(Text("Open note \(name)"))
    }
}

/// The due date as a short text: "Today", "Tomorrow", else the day and month, with the time when there is one.
enum TaskDueText {
    static func text(_ due: TaskDue, now: Date = Date()) -> String {
        var parts: [String] = []
        if let today = TaskDates.day(now) {
            if due.date == today {
                parts.append(String(localized: "Today"))
            } else if due.date == today.adding(days: 1) {
                parts.append(String(localized: "Tomorrow"))
            } else if let date = TaskDates.date(due.date) {
                let sameYear = due.date.year == today.year
                parts.append(
                    sameYear
                        ? date.formatted(.dateTime.day().month(.abbreviated))
                        : date.formatted(.dateTime.day().month(.abbreviated).year()))
            }
        }
        if parts.isEmpty { parts.append("\(due.date)") }
        if let time = due.time { parts.append("\(time)") }
        return parts.joined(separator: " ")
    }
}
