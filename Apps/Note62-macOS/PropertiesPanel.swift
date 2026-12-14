import AppKit
import EditorKit
import SharedUI
import SwiftUI
import TasksKit

/// The Properties tab (docs/09): the frontmatter of the open note as fields, each with the editor of its type. A
/// change is an edit of the open editor (`OpenNote.editProperties`), so it is saved like typing, ⌘Z takes it back,
/// and nothing writes the file behind the editor.
struct PropertiesPanel: View {
    let session: VaultSession
    @State private var state = PropertiesState.none
    @State private var loadedPath: String?
    @State private var adding: AddKind?
    /// The last change was refused (it would have damaged the text), so it was not applied.
    @State private var refused = false
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Properties") {
                if session.openNote != nil, !session.showsNonNote, !isInvalid, !state.isReadOnly { addMenu }
            }
            if let note = session.openNote, !session.showsNonNote {
                content(note)
            } else {
                PanelNoNote(session: session)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: session.openNote?.text) {
            guard let note = session.openNote else {
                state = .none
                loadedPath = nil
                return
            }
            // The first reading is at once, typing in the editor is followed after a short pause.
            if loadedPath == note.path { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled else { return }
            state = FrontmatterEditing.state(of: note.text)
            loadedPath = note.path
        }
        .onChange(of: session.openNote?.path) {
            adding = nil
            refused = false
        }
    }

    private var isInvalid: Bool {
        if case .invalid = state { return true }
        return false
    }

    @ViewBuilder private func content(_ note: OpenNote) -> some View {
        switch state {
        case .invalid(let message, let line):
            PanelEmpty(
                symbol: "exclamationmark.triangle", title: "The properties cannot be read",
                text: "The frontmatter is not valid YAML (line \(line)): \(message). Fix it in the editor.")
        default:
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if state.isReadOnly {
                        notice(
                            "The frontmatter is written as a flow mapping ({…}), so it is shown here but not edited. Edit it in the editor."
                        )
                    } else if refused {
                        notice(
                            "The change was not saved: it would have damaged other properties. Edit the frontmatter in the editor."
                        )
                    }
                    if state.properties.isEmpty && adding == nil {
                        Text("This note has no properties. Add one with +.")
                            .chromeFont(12).foregroundStyle(chrome.muted)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                    }
                    ForEach(state.properties) { property in
                        PropertyRow(property: property, session: session) { change in apply(change, to: note) }
                            .disabled(state.isReadOnly)
                    }
                    if let kind = adding {
                        NewPropertyRow(
                            kind: kind, existing: Set(state.properties.map(\.key)),
                            add: { key in
                                apply({ FrontmatterEditing.setting(kind.defaultValue, for: key, in: $0) }, to: note)
                                adding = nil
                            },
                            cancel: { adding = nil })
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func notice(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .chromeFont(12).foregroundStyle(chrome.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 8)
    }

    private func apply(_ change: (String) -> String?, to note: OpenNote) {
        // A refused change (nil) is told to the user; an unchanged text is not a refusal.
        refused = change(note.editor.text) == nil
        note.editProperties(change)
        // The panel shows the change at once, not after the pause of the reading.
        state = FrontmatterEditing.state(of: note.editor.text)
    }

    private var addMenu: some View {
        Menu {
            ForEach(AddKind.allCases) { kind in
                Button {
                    adding = kind
                } label: {
                    Label(kind.title, systemImage: kind.symbol)
                }
            }
        } label: {
            HeaderIcon(symbol: "plus", framed: true)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("Add Property")
        .accessibilityLabel(Text("Add Property"))
    }
}

/// The types a new property can have.
private enum AddKind: String, CaseIterable, Identifiable {
    case text
    case number
    case date
    case checkbox
    case list
    case tags

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .text: "Text"
        case .number: "Number"
        case .date: "Date"
        case .checkbox: "Checkbox"
        case .list: "List"
        case .tags: "Tags"
        }
    }

    var symbol: String {
        switch self {
        case .text: "textformat"
        case .number: "number"
        case .date: "calendar"
        case .checkbox: "checkmark.square"
        case .list: "list.bullet"
        case .tags: "tag"
        }
    }

    var defaultValue: PropertyValue {
        switch self {
        case .text: .text("")
        case .number: .number("0")
        case .date: .date((TaskDates.day(Date())?.description ?? "1970-01-01"))
        case .checkbox: .bool(false)
        case .list: .list([])
        case .tags: .tags([])
        }
    }
}

// MARK: - Rows

private typealias Change = (String) -> String?

private struct PropertyRow: View {
    let property: Property
    let session: VaultSession
    let apply: (@escaping Change) -> Void
    @Environment(\.chrome) private var chrome
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    private func set(_ value: PropertyValue) {
        let key = property.key
        apply { FrontmatterEditing.setting(value, for: key, in: $0) }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(property.key)
                .chromeFont(11.5)
                .foregroundStyle(chrome.muted)
                .lineLimit(1)
                .frame(width: 78, alignment: .leading)
                .help(property.key)
            editor
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                let key = property.key
                apply { FrontmatterEditing.removing(key, from: $0) }
            } label: {
                Image(systemName: "minus.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(chrome.faint)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(hovering && isEnabled ? 1 : 0)
            .help("Remove Property")
            .accessibilityLabel(Text("Remove Property"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 3)
        .onHover { hovering = $0 }
    }

    @ViewBuilder private var editor: some View {
        switch property.value {
        case .text(let text):
            CommitField(text: text, placeholder: "Empty") { set(.text($0)) }
        case .number(let text):
            CommitField(
                text: text, placeholder: "0", validate: { FrontmatterEditing.isNumber($0) },
                commit: { set(.number($0)) })
        case .date(let text):
            DateField(text: text) { set(.date($0)) }
        case .dateTime(let text):
            CommitField(
                text: text, placeholder: "", validate: { FrontmatterEditing.isTimestamp($0) },
                commit: { set(.dateTime($0)) })
        case .bool(let flag):
            Toggle("", isOn: Binding(get: { flag }, set: { set(.bool($0)) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
        case .list(let items):
            ChipsEditor(items: items, isTags: false) { set(.list($0)) }
        case .tags(let items):
            ChipsEditor(items: items, isTags: true) { set(.tags($0)) }
        case .link(let text):
            HStack(spacing: 4) {
                CommitField(text: text, placeholder: "") { set(.link($0)) }
                Button {
                    open(link: text)
                } label: {
                    Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .medium))
                        .foregroundStyle(chrome.accentText)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open the link")
                .accessibilityLabel(Text("Open the link"))
            }
        case .unsupported(let text):
            Text(text).chromeFont(12).foregroundStyle(chrome.muted).lineLimit(3)
        }
    }

    private func open(link text: String) {
        if let url = URL(string: text), url.scheme == "http" || url.scheme == "https" {
            NSWorkspace.shared.open(url)
        } else {
            session.openLink(written: text)
        }
    }
}

/// A text field that writes its value when the user presses Return or leaves the field, not on every key.
private struct CommitField: View {
    let text: String
    let placeholder: LocalizedStringKey
    var validate: (String) -> Bool = { _ in true }
    let commit: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool
    @Environment(\.chrome) private var chrome

    var body: some View {
        TextField(placeholder, text: $draft)
            .textFieldStyle(.plain)
            .chromeFont(12)
            .foregroundStyle(chrome.text)
            .focused($focused)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5).fill(focused ? chrome.control : chrome.hover.opacity(0.5)))
            .onAppear { draft = text }
            .onChange(of: text) { if !focused { draft = text } }
            .onSubmit(save)
            .onChange(of: focused) { if !focused { save() } }
    }

    private func save() {
        guard draft != text else { return }
        if validate(draft) { commit(draft) } else { draft = text }
    }
}

/// A date without a time: the day as text in the form of the locale (`1. 1. 2027`) in the look of the other fields.
/// A click opens the date picker of the due date of a task (no repeat, no time); typing a day is allowed too, and
/// text that is not a day is dropped. The note keeps `YYYY-MM-DD`.
private struct DateField: View {
    let text: String
    let commit: (String) -> Void
    @State private var picking = false
    @Environment(\.chrome) private var chrome

    private var day: TaskDate? { TaskDate(text) }

    var body: some View {
        CommitField(
            text: day.map { PropertyDateText.text(for: $0) } ?? text, placeholder: "Date",
            validate: { PropertyDateText.date(from: $0) != nil },
            commit: { input in PropertyDateText.date(from: input).map { commit($0.description) } }
        )
        .overlay(alignment: .trailing) {
            Button {
                picking = true
            } label: {
                Image(systemName: "calendar").font(.system(size: 10)).foregroundStyle(chrome.faint)
                    .frame(width: 20, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Pick a date")
            .accessibilityLabel(Text("Pick a date"))
        }
        .popover(isPresented: $picking, arrowEdge: .bottom) {
            PropertyDatePopover(date: day) { picked in
                picking = false
                commit(picked.description)
            }
        }
    }
}

/// The date picker of the due date of a task (`DatePickerPanel`), without time and without repeat.
private struct PropertyDatePopover: View {
    let apply: (TaskDate) -> Void
    @Environment(\.chrome) private var chrome
    @Environment(\.dismiss) private var dismiss
    @State private var model: DatePopupModel

    init(date: TaskDate?, apply: @escaping (TaskDate) -> Void) {
        self.apply = apply
        let today = TaskDates.day(Date()) ?? TaskDate(year: 1970, month: 1, day: 1)!
        let model = DatePopupModel(
            value: DatePickerValue(date: date ?? today), allowsTime: false, today: today, mode: .edit(canRemove: false))
        model.onAccept = { apply($0.date) }
        _model = State(initialValue: model)
    }

    var body: some View {
        DatePickerPanel(model: model, palette: DuePopover.palette(chrome), capturesKeys: true)
            .solidPopover()
            .onAppear { model.onCancel = { dismiss() } }
    }
}

/// The items of a list: chips with a × and a field that adds one (commas split several).
private struct ChipsEditor: View {
    let items: [String]
    let isTags: Bool
    let change: ([String]) -> Void
    @State private var draft = ""
    @Environment(\.chrome) private var chrome

    var body: some View {
        ChipFlow(spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(spacing: 3) {
                    Text(verbatim: isTags ? "#\(item)" : item).lineLimit(1)
                    Button {
                        var rest = items
                        rest.remove(at: index)
                        change(rest)
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 8, weight: .semibold))
                            .frame(width: 12, height: 12).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Remove \(item)"))
                }
                .chromeFont(11.5)
                .foregroundStyle(isTags ? chrome.accentText : chrome.text)
                .padding(.leading, 6)
                .padding(.trailing, 3)
                .padding(.vertical, 2)
                .background(Capsule().fill(isTags ? chrome.accentSoft : chrome.control))
            }
            TextField("Add", text: $draft)
                .textFieldStyle(.plain)
                .chromeFont(11.5)
                .frame(width: 52)
                .padding(.vertical, 2)
                .onSubmit(add)
        }
    }

    private func add() {
        let words = draft.split(whereSeparator: { $0 == "," || (isTags && $0.isWhitespace) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .map { isTags && $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }
            .filter { !$0.isEmpty }
        draft = ""
        guard !words.isEmpty else { return }
        change(items + words)
    }
}

/// Lays the chips out in rows, a new row when the next one does not fit.
private struct ChipFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(width: bounds.width, subviews: subviews)
        for (index, origin) in result.origins.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, origins: [CGPoint]) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxX: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: maxX, height: y + rowHeight), origins)
    }
}

/// The row that asks for the name of a new property.
private struct NewPropertyRow: View {
    fileprivate let kind: AddKind
    let existing: Set<String>
    let add: (String) -> Void
    let cancel: () -> Void
    @State private var key = ""
    @FocusState private var focused: Bool
    @Environment(\.chrome) private var chrome

    private var trimmed: String { key.trimmingCharacters(in: .whitespaces) }
    private var problem: LocalizedStringKey? {
        if trimmed.isEmpty { return nil }
        if existing.contains(trimmed) { return "A property with this name exists." }
        if !FrontmatterEditing.isValidKey(trimmed) { return "This name cannot be used." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Image(systemName: kind.symbol).font(.system(size: 11)).foregroundStyle(chrome.muted)
                    .frame(width: 78, alignment: .leading)
                TextField("Name of the property", text: $key)
                    .textFieldStyle(.plain)
                    .chromeFont(12)
                    .focused($focused)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 5).fill(chrome.control))
                    .onSubmit { if !trimmed.isEmpty, problem == nil { add(trimmed) } }
                    .onExitCommand(perform: cancel)
                Button(action: cancel) {
                    Image(systemName: "xmark.circle").font(.system(size: 11)).foregroundStyle(chrome.faint)
                        .frame(width: 16, height: 16).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Cancel")
                .accessibilityLabel(Text("Cancel"))
            }
            if let problem {
                Text(problem).chromeFont(11).foregroundStyle(chrome.dangerText).padding(.leading, 86)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 3)
        .onAppear { focused = true }
    }
}
