import EditorKit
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
    @State private var edit = FieldEdit()
    @State private var datePopover = false
    /// The date popover opens with the recurrence editor ("Custom…" of the Repeat menu).
    @State private var customRecurrence = false
    @FocusState private var fieldFocused: Bool

    private var task: TaskItem { row.task }
    private var isClosed: Bool { task.state == .done || task.state == .cancelled }
    /// Muted like a closed task, but not struck through: the task is not finished, it is only put aside.
    private var isMuted: Bool { isClosed || task.state == .postponed }

    var body: some View {
        // One line per task: the marker, the text, the date, tags and repeat, and the note at the right end. The
        // text takes all the room the note link does not need; when the row is narrow the folder of the link is cut
        // first, then the text; the name of the note stays. When too little is left for the text, everything after it
        // goes to a second line.
        TaskRowLayout(spacing: 8, minHeight: 26) {
            TaskCircle(state: task.state, label: stateLabel) { model.toggle(row) }
            textLine
            details
            NoteLink(link: row.noteLink) { model.open(row) }
            // Invisible: only measures the name of the note, which the link keeps when it is cut.
            Text(verbatim: row.noteLink.name).chromeFont(11.5).fixedSize().hidden().accessibilityHidden(true)
        }
        .padding(.horizontal, 8)
        .background(chrome.rect(6).fill(hovering ? chrome.hover : .clear))
        .padding(.horizontal, -8)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        #if DEBUG
        // `-N62DebugDuePopover YES` opens the date popover of the first task of the view (screenshots).
        .task {
            let first = model.sections.first?.rows.first?.id == row.id
            if UserDefaults.standard.bool(forKey: "N62DebugDuePopover") && first {
                try? await Task.sleep(for: .seconds(2))
                datePopover = true
            }
        }
        #endif
        .contextMenu { menu }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: model.textParts(of: row).spokenText))
        .accessibilityValue(accessibilityValue)
    }

    // MARK: Parts

    @ViewBuilder private var textLine: some View {
        if editing {
            TextField("Task", text: Binding(get: { edit.text }, set: { edit.text = $0 }))
                .textFieldStyle(.plain)
                .chromeFont(13)
                // The colors of the palette, not of the system: the list may be on a light page in a dark window.
                .foregroundStyle(chrome.text)
                .tint(chrome.accent)
                .focused($fieldFocused)
                .onSubmit(commitText)
                .onExitCommand {
                    editing = false
                    edit.cancel()
                }
                .onChange(of: fieldFocused) { _, focused in if !focused, editing { commitText() } }
                // The session wrote the text while the row stays: the edit is over.
                .onChange(of: edit.isActive) { _, active in if !active { editing = false } }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(chrome.rect(5).strokeBorder(chrome.accent, lineWidth: 1.5))
        } else {
            Text(linkedText)
                .environment(\.openURL, OpenURLAction(handler: openTextLink))
                .chromeFont(13)
                .strikethrough(isClosed)
                .foregroundStyle(isMuted ? chrome.muted : chrome.text)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(Text(linkedText))
                .contentShape(Rectangle())
                .onTapGesture(count: 2, perform: beginEditing)
        }
    }

    /// The parts after the text, the due date first; each is a view of its own for `TaskRowLayout`.
    @ViewBuilder private var details: some View {
        dueButton.layoutPriority(1)
        priorityMenu.vanishing().layoutPriority(task.priority == nil ? 0 : 1)
        ForEach(task.tags, id: \.self) { tag in
            Text(verbatim: "#\(tag)").chromeFont(11.5).foregroundStyle(chrome.tag).lineLimit(1)
        }
        if let repeatText {
            Label {
                CutTextLayout { Text(verbatim: repeatText) }
            } icon: {
                AppIconView(.recurrence)
            }
            .chromeFont(11.5)
            .foregroundStyle(chrome.muted)
            .lineLimit(1)
            .vanishing()
        }
        if row.subtaskCount > 0 {
            Text(verbatim: CountText.ratio(row.completedSubtaskCount, of: row.subtaskCount))
                .chromeFont(12)
                .foregroundStyle(chrome.muted)
                .monospacedDigit()
                .fixedSize()
                .help(Text("Subtasks done"))
                .vanishing()
        }
    }

    /// The due date as a chip of the design (soft accent, red when overdue); without a date a calendar button
    /// appears while the pointer is over the row.
    @ViewBuilder private var dueButton: some View {
        Button {
            customRecurrence = false
            datePopover = true
        } label: {
            if let due = task.due {
                TaskDueChip(due: due, isOverdue: row.isOverdue).lineLimit(1)
            } else {
                AppIconView(.calendar, size: 13)
                    .foregroundStyle(chrome.muted)
                    .opacity(hovering || datePopover ? 1 : 0)
                    .padding(.horizontal, 4)
            }
        }
        .buttonStyle(.plain)
        .help(Text("Change the due date"))
        .accessibilityLabel(task.due == nil ? Text("Set a due date") : Text("Change the due date"))
        .popover(isPresented: $datePopover, arrowEdge: .bottom) {
            DuePopover(
                task: task, customRecurrence: customRecurrence,
                set: { value in
                    datePopover = false
                    model.setSchedule(value, of: row, fromRepeatMenu: customRecurrence)
                },
                remove: {
                    datePopover = false
                    model.setDue(nil, of: row)
                }
            )
            .solidPopover()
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
                AppIconView(.flag, size: 13)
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
        Button("Change the due date…") {
            customRecurrence = false
            datePopover = true
        }
        recurrenceMenu
        Divider()
        Button("Mark as Open") { model.setState(.open, of: row) }.disabled(task.state == .open)
        Button("Mark as In Progress") { model.setState(.inProgress, of: row) }.disabled(task.state == .inProgress)
        Button("Mark as Postponed") { model.setState(.postponed, of: row) }.disabled(task.state == .postponed)
        Button("Mark as Done") { model.setState(.done, of: row) }.disabled(task.state == .done)
        Button("Mark as Cancelled") { model.setState(.cancelled, of: row) }.disabled(task.state == .cancelled)
        Divider()
        Button("Open Note") { model.open(row) }
    }

    /// The repeat of the task (docs/07): Don't Repeat, the quick choices of the date picker, a repeat written by hand
    /// as one more checked entry, and "Custom…", which opens the date popover with the recurrence editor.
    private var recurrenceMenu: some View {
        let state = RecurrenceMenuState(task.recurrence)
        return Menu("Repeat") {
            Section { repeatToggle(.none, state) }
            Section {
                ForEach(RecurrenceQuickChoice.repeating, id: \.self) { repeatToggle($0, state) }
            }
            Section {
                if let written = state.handWritten {
                    Toggle(
                        RecurrenceLabel.text(for: written),
                        isOn: Binding(get: { true }, set: { _ in openCustomRecurrence() }))
                }
                Button(RecurrenceQuickChoice.custom.title) { openCustomRecurrence() }
            }
        }
    }

    private func repeatToggle(_ choice: RecurrenceQuickChoice, _ state: RecurrenceMenuState) -> some View {
        Toggle(
            choice.title,
            isOn: Binding(
                get: { state.isChecked(choice) }, set: { _ in model.setRecurrence(choice.recurrence, of: row) }))
    }

    private func openCustomRecurrence() {
        customRecurrence = true
        datePopover = true
    }

    // MARK: Editing the text

    private func beginEditing() {
        model.beginTextEdit(of: row, in: edit)
        editing = true
        fieldFocused = true
    }

    /// The text with its links shown by their labels; a link that points somewhere is coloured, underlined and
    /// clickable.
    private var linkedText: AttributedString {
        var result = AttributedString()
        for (index, part) in model.textParts(of: row).enumerated() {
            var piece = AttributedString(part.text)
            if part.isLink, let url = part.url ?? URL(string: "\(Self.linkScheme):\(index)") {
                piece.link = url
                piece.foregroundColor = chrome.accentText
                piece.swiftUI.underlineStyle = .single
            }
            result += piece
        }
        return result
    }

    private static let linkScheme = "note62-task-link"

    private func openTextLink(_ url: URL) -> OpenURLAction.Result {
        guard url.scheme == Self.linkScheme else { return .systemAction }
        let parts = model.textParts(of: row)
        guard let index = Int(url.absoluteString.dropFirst(Self.linkScheme.count + 1)), parts.indices.contains(index),
            let link = parts[index].link
        else { return .discarded }
        model.openLink(link, of: row)
        return .handled
    }

    private func commitText() {
        editing = false
        edit.commit()
    }

    // MARK: Text

    private var repeatText: String? { task.recurrence.map { RecurrenceLabel.text(for: $0) } }

    private var stateLabel: LocalizedStringKey {
        switch task.state {
        case .open: "Task open"
        case .inProgress: "Task in progress"
        case .done: "Task done"
        case .cancelled: "Task cancelled"
        case .postponed: "Task postponed"
        }
    }

    private var accessibilityValue: Text {
        var parts: [String] = []
        if let due = task.due { parts.append(TaskDueText.text(due)) }
        if let priority = task.priority { parts.append(priority.token) }
        parts.append(row.noteLink.fullPath)
        return Text(verbatim: parts.joined(separator: ", "))
    }
}

extension View {
    /// Lets `TaskRowLayout` give a part of fixed size no width, and then nothing of it is drawn.
    fileprivate func vanishing() -> some View {
        frame(minWidth: 0, alignment: .leading).clipped()
    }
}

/// The due date as a chip (soft accent; red or the overdue pair of the theme when overdue): in the list of tasks and on
/// the cards of a board.
struct TaskDueChip: View {
    let due: TaskDue
    let isOverdue: Bool
    @Environment(\.chrome) private var chrome

    var body: some View {
        Text(verbatim: TaskDueText.text(due))
            .chromeFont(11.5, .medium)
            .foregroundStyle(text)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background { chip }
    }

    private var text: Color {
        guard isOverdue else { return chrome.accentText }
        return chrome.overdueChip?.label ?? chrome.onTint(.danger).dangerText
    }

    /// Overdue is the pair of the theme, or the "danger" tint, composed over the background it lies on; otherwise the
    /// soft accent pair.
    @ViewBuilder private var chip: some View {
        let shape = chrome.chipRect(4)
        if isOverdue, let overdue = chrome.overdueChip {
            shape.fill(overdue.fill)
        } else if isOverdue {
            Color.clear.tintedSurface(in: shape, .danger)
        } else {
            shape.fill(chrome.accentSoft)
        }
    }
}

/// The marker in front of a task, as in the preview: a rounded square, empty, half filled, filled with a check, or
/// with a minus (cancelled) or a tilde (postponed).
struct TaskCircle: View {
    let state: TaskState
    let label: LocalizedStringKey
    let action: () -> Void
    @Environment(\.chrome) private var chrome

    private static let corner: CGFloat = 4

    var body: some View {
        let square = RoundedRectangle.checkBox(Self.corner)
        Button(action: action) {
            ZStack {
                switch state {
                case .open:
                    square.strokeBorder(chrome.checkboxBorder, lineWidth: 1.5)
                case .inProgress:
                    square.strokeBorder(chrome.checkboxDone?.fill ?? chrome.accent, lineWidth: 1.5)
                    square
                        .fill(chrome.checkboxDone?.fill ?? chrome.accent)
                        .mask(alignment: .leading) { Rectangle().frame(width: 8) }
                case .done:
                    square.fill(chrome.checkboxDone?.fill ?? chrome.accentFill)
                    AppIconView(.check, size: 10)
                        .foregroundStyle(chrome.checkboxDone?.label ?? chrome.onAccentFill)
                case .cancelled:
                    square.strokeBorder(chrome.checkboxBorder, lineWidth: 1.5)
                    Rectangle().fill(chrome.checkboxBorder).frame(width: 8, height: 1.5)
                case .postponed:
                    square.strokeBorder(chrome.checkboxBorder, lineWidth: 1.5)
                    Text(verbatim: "~").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(chrome.checkboxBorder)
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

/// The link to the note a task is from, `Folder/Name` (the name only for a note in the root of the vault); a click
/// opens the note on the line of the task. The folder is cut at its start when there is no room, the name last.
private struct NoteLink: View {
    let link: TaskNoteLink
    let action: () -> Void
    @Environment(\.chrome) private var chrome
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                AppIconView(.note, size: 11.5).padding(.trailing, 4)
                CutTextLayout {
                    if let prefix = link.folderPrefix {
                        Text(verbatim: prefix).lineLimit(1).truncationMode(.head)
                    }
                    Text(verbatim: link.name).lineLimit(1).truncationMode(.middle)
                }
            }
            .chromeFont(11.5)
            .foregroundStyle(hovering ? chrome.accentText : chrome.muted)
            .underline(hovering)
            .frame(maxWidth: 280, alignment: .trailing)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(Text("Open note \(link.fullPath)"))
        .accessibilityLabel(Text("Open note \(link.fullPath)"))
        .accessibilityHint(Text("Open the note on the line of the task"))
    }
}
