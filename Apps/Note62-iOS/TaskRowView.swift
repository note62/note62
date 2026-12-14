import SharedUI
import SwiftUI
import TasksKit

/// A task in a list: the marker of its state, the text, the due date, priority, tags and the note it is from.
struct TaskRowView: View {
    let row: TaskViewRow
    let model: TaskViewModel
    let open: (TaskViewRow) -> Void
    @Environment(\.themePalette) private var palette

    private var task: TaskItem { row.task }
    private var isClosed: Bool { task.state == .done || task.state == .cancelled || task.state == .postponed }
    private var isStruck: Bool { task.state == .done || task.state == .cancelled }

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
        .listRowSeparatorTint(palette.border)
        .listRowBackground(Color.clear)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if !isClosed {
                Button {
                    model.complete(row)
                } label: {
                    Label("Done", systemImage: "checkmark").foregroundStyle(palette.background)
                }
                .tint(palette.accent)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if !isClosed {
                Button {
                    model.postponeToTomorrow(row)
                } label: {
                    Label("Tomorrow", systemImage: "calendar.badge.clock").foregroundStyle(palette.background)
                }
                .tint(palette.text)
            }
        }
    }

    private var details: some View {
        HStack(spacing: 8) {
            if let due = task.due {
                Text(verbatim: TaskDueText.text(due))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(row.isOverdue ? palette.dangerText : palette.accentText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(row.isOverdue ? palette.danger.opacity(0.14) : palette.accentSoft))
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
            Image(systemName: "doc.text").padding(.trailing, 4)
            if let prefix = link.folderPrefix {
                Text(verbatim: prefix).lineLimit(1).truncationMode(.head).layoutPriority(-1)
            }
            Text(verbatim: link.name).lineLimit(1).truncationMode(.middle).layoutPriority(1)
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
                    square.strokeBorder(palette.faint, lineWidth: 1.5)
                case .inProgress:
                    square.strokeBorder(palette.accent, lineWidth: 1.5)
                    square
                        .fill(palette.accent)
                        .mask(alignment: .leading) { Rectangle().frame(width: side / 2) }
                case .done:
                    square.fill(palette.accent)
                    Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(palette.background)
                case .cancelled:
                    square.strokeBorder(palette.faint, lineWidth: 1.5)
                    Rectangle().fill(palette.faint).frame(width: side / 2, height: 1.5)
                case .postponed:
                    square.strokeBorder(palette.faint, lineWidth: 1.5)
                    Text(verbatim: "~").font(.footnote.weight(.bold)).foregroundStyle(palette.faint)
                }
            }
            .frame(width: side, height: side)
            .frame(width: 44, height: 44)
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
