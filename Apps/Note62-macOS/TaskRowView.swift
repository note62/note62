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
        // first, then the text; the name of the note stays.
        TaskRowLayout(spacing: 8) {
            TaskCircle(state: task.state, label: stateLabel) { model.toggle(row) }
            textLine
            details
            NoteLink(link: row.noteLink) { model.open(row) }
            // Invisible: only measures the name of the note, which the link keeps when it is cut.
            Text(verbatim: row.noteLink.name).chromeFont(11.5).fixedSize().hidden().accessibilityHidden(true)
        }
        .frame(minHeight: 26)
        .padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? chrome.hover : .clear))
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
        .accessibilityLabel(Text(verbatim: task.text))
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
                .background(RoundedRectangle(cornerRadius: 5).strokeBorder(chrome.accent, lineWidth: 1.5))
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

    private var details: some View {
        HStack(spacing: 6) {
            dueButton
            priorityMenu
            ForEach(task.tags, id: \.self) { tag in
                Text(verbatim: "#\(tag)").chromeFont(11.5).foregroundStyle(chrome.tag).lineLimit(1)
            }
            if let repeatText {
                Label {
                    Text(verbatim: repeatText)
                } icon: {
                    AppIconView(.recurrence)
                }
                .chromeFont(11.5)
                .foregroundStyle(chrome.muted)
                .lineLimit(1)
            }
            if row.subtaskCount > 0 {
                Text(verbatim: CountText.ratio(row.completedSubtaskCount, of: row.subtaskCount))
                    .chromeFont(12)
                    .foregroundStyle(chrome.muted)
                    .monospacedDigit()
                    .help(Text("Subtasks done"))
            }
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
                TaskDueChip(due: due, isOverdue: row.isOverdue)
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

    /// The text with its links shown by their labels; a link that points somewhere is coloured and clickable.
    private var linkedText: AttributedString {
        var result = AttributedString()
        for (index, part) in model.textParts(of: row).enumerated() {
            var piece = AttributedString(part.text)
            if part.isLink, let url = part.url ?? URL(string: "\(Self.linkScheme):\(index)") {
                piece.link = url
                piece.foregroundColor = chrome.accentText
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

/// The row of a task: marker, text, details, note link and an invisible measure of the note name. The marker keeps
/// its size, the details too unless they do not fit next to the link; the text and the link share the rest by
/// `TaskRowWidths`.
private struct TaskRowLayout: Layout {
    let spacing: CGFloat
    /// The icon of the link and the gap after it (`NoteLink`).
    private static let linkIconWidth: CGFloat = 15.5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let height = subviews.prefix(4).map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        return CGSize(width: proposal.width ?? 400, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 5 else { return }
        let marker = subviews[0].sizeThatFits(.unspecified)
        let linkIdeal = subviews[3].sizeThatFits(.unspecified).width
        let linkMinimum = min(linkIdeal, Self.linkIconWidth + subviews[4].sizeThatFits(.unspecified).width)
        let room = bounds.width - marker.width - 3 * spacing
        // The details give way only when they do not fit next to the shortest link.
        let detailsWidth = min(subviews[2].sizeThatFits(.unspecified).width, max(0, room - linkMinimum))
        let share = TaskRowWidths.widths(
            available: room - detailsWidth,
            textIdeal: subviews[1].sizeThatFits(.unspecified).width,
            linkIdeal: linkIdeal,
            linkMinimum: linkMinimum)
        func put(_ view: LayoutSubview, at x: CGFloat, width: CGFloat) {
            view.place(
                at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                proposal: ProposedViewSize(width: width, height: bounds.height))
        }
        // The details follow the text; the link stays at the right end.
        let textWidth = min(share.text, subviews[1].sizeThatFits(.unspecified).width)
        put(subviews[0], at: bounds.minX, width: marker.width)
        put(subviews[1], at: bounds.minX + marker.width + spacing, width: textWidth)
        put(subviews[2], at: bounds.minX + marker.width + textWidth + 2 * spacing, width: detailsWidth)
        put(subviews[3], at: bounds.maxX - share.link, width: share.link)
        put(subviews[4], at: bounds.minX, width: 0)
    }
}

/// The due date as a chip (soft accent, red when overdue): in the list of tasks and on the cards of a board.
struct TaskDueChip: View {
    let due: TaskDue
    let isOverdue: Bool
    @Environment(\.chrome) private var chrome

    var body: some View {
        Text(verbatim: TaskDueText.text(due))
            .chromeFont(11.5, .medium)
            .foregroundStyle(isOverdue ? chrome.onTint(.danger).dangerText : chrome.accentText)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background { chip }
    }

    /// Overdue is the "danger" tint, composed over the background it lies on; otherwise the soft accent pair.
    @ViewBuilder private var chip: some View {
        if isOverdue {
            Color.clear.tintedSurface(in: RoundedRectangle(cornerRadius: 4), .danger)
        } else {
            RoundedRectangle(cornerRadius: 4).fill(chrome.accentSoft)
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
                    square.fill(chrome.accentFill)
                    AppIconView(.check, size: 10).foregroundStyle(chrome.onAccentFill)
                case .cancelled:
                    square.strokeBorder(chrome.faint, lineWidth: 1.5)
                    Rectangle().fill(chrome.faint).frame(width: 8, height: 1.5)
                case .postponed:
                    square.strokeBorder(chrome.faint, lineWidth: 1.5)
                    Text(verbatim: "~").font(.system(size: 11, weight: .bold)).foregroundStyle(chrome.faint)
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
                if let prefix = link.folderPrefix {
                    Text(verbatim: prefix).lineLimit(1).truncationMode(.head).layoutPriority(-1)
                }
                Text(verbatim: link.name).lineLimit(1).truncationMode(.middle).layoutPriority(1)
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
