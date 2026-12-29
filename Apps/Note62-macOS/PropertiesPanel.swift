import AppKit
import EditorKit
import IconKitUI
import SharedUI
import SwiftUI
import TasksKit

/// The Properties section of the Note tab (docs/09): the frontmatter of the open note as fields, each with the editor
/// of its type. A change is an edit of the open editor (`OpenNote.editProperties`), so it is saved like typing, ⌘Z
/// takes it back, and nothing writes the file behind the editor.
struct PropertiesPanel: View {
    let session: VaultSession
    @State private var model = NotePropertiesModel()
    @State private var adding: NewPropertyKind?
    /// The folding of the section (the key of `PanelSection`): adding a property unfolds it.
    @AppStorage("N62PanelSectionFolded.note.properties") private var folded = false
    @Environment(\.chrome) private var chrome

    var body: some View {
        PanelSection(
            id: "note.properties", title: "Properties", count: session.openNote == nil ? nil : state.properties.count,
            trailing: {
                if session.openNote != nil, !session.showsNonNote, !isInvalid, !state.isReadOnly { addMenu }
            },
            content: {
                if let note = session.openNote, !session.showsNonNote {
                    content(note)
                }
            }
        )
        .task(id: session.openNote?.text) {
            // The first reading is at once, typing in the editor is followed after a short pause.
            if let note = session.openNote, model.notePath == note.path {
                try? await Task.sleep(for: .milliseconds(150))
            }
            guard !Task.isCancelled else { return }
            follow()
        }
        // A rename or a move changes no text: what is typed goes on at the new path.
        .onChange(of: session.note) { follow() }
        // Another tab of the panel, or the panel hidden: what is typed is not lost.
        .onDisappear { model.commitAll(in: session) }
        .onChange(of: session.openNote?.path) {
            adding = nil
        }
    }

    private var state: PropertiesState { model.state }

    /// Reads the open note and keeps the model among the forms a window commits before it leaves the note.
    private func follow() {
        if !model.follow(session) { model.read(session.openNote) }
    }

    private var isInvalid: Bool {
        if case .invalid = state { return true }
        return false
    }

    @ViewBuilder private func content(_ note: OpenNote) -> some View {
        switch state {
        case .invalid(let message, let line):
            notice("The frontmatter is not valid YAML (line \(line)): \(message). Fix it in the editor.")
        default:
            VStack(alignment: .leading, spacing: 0) {
                if state.isReadOnly {
                    notice(
                        "The frontmatter is written as a flow mapping ({…}), so it is shown here but not edited. Edit it in the editor."
                    )
                } else if model.isRefused {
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
                    PropertyRow(property: property, model: model, session: session)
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
        }
    }

    private func notice(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .chromeFont(12).foregroundStyle(chrome.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 8)
    }

    private func apply(_ change: (String) -> String?, to note: OpenNote) {
        model.apply(change, to: note)
    }

    private var addMenu: some View {
        Menu {
            ForEach(NewPropertyKind.allCases) { kind in
                Button {
                    folded = false
                    adding = kind
                } label: {
                    Label(kind.title, icon: kind.symbol)
                }
            }
        } label: {
            HeaderIcon(symbol: .add)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("Add Property")
        .accessibilityLabel(Text("Add Property"))
    }
}

extension NewPropertyKind {
    fileprivate var title: LocalizedStringKey {
        switch self {
        case .text: "Text"
        case .number: "Number"
        case .date: "Date"
        case .checkbox: "Checkbox"
        case .list: "List"
        case .tags: "Tags"
        }
    }

    fileprivate var symbol: AppIcon {
        switch self {
        case .text: .textType
        case .number: .number
        case .date: .calendar
        case .checkbox: .checkSquare
        case .list: .bulletList
        case .tags: .tag
        }
    }
}

// MARK: - Rows

private struct PropertyRow: View {
    let property: Property
    let model: NotePropertiesModel
    let session: VaultSession
    @Environment(\.chrome) private var chrome
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    private func set(_ value: PropertyValue) {
        model.set(value, for: property.key, in: session)
    }

    private var field: CommitField {
        CommitField(property: property, model: model, session: session)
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
                model.remove(property.key, in: session)
            } label: {
                AppIconView(.minusCircle, size: 12)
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
        case .text:
            field.placeholder("Empty")
        case .number:
            field.placeholder("0")
        case .date(let text):
            DateField(text: text, field: field.placeholder("Date")) { set(.date($0)) }
        case .dateTime:
            field
        case .bool(let flag):
            Toggle("", isOn: Binding(get: { flag }, set: { set(.bool($0)) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
        case .list(let items):
            ChipsEditor(key: property.key, items: items, isTags: false, model: model, session: session) {
                set(.list($0))
            }
        case .tags(let items):
            ChipsEditor(key: property.key, items: items, isTags: true, model: model, session: session) {
                set(.tags($0))
            }
        case .link(let text):
            HStack(spacing: 4) {
                field
                Button {
                    open(link: text)
                } label: {
                    AppIconView(.arrowUpRight, size: 11)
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

/// A text field that writes its value when the user presses Return or leaves the field, not on every key. What is
/// typed lives in the model, so a window that leaves the vault or the note writes it first.
private struct CommitField: View {
    let property: Property
    let model: NotePropertiesModel
    let session: VaultSession
    var prompt: LocalizedStringKey = ""
    @FocusState private var focused: Bool
    @Environment(\.chrome) private var chrome

    func placeholder(_ prompt: LocalizedStringKey) -> CommitField {
        var field = self
        field.prompt = prompt
        return field
    }

    var body: some View {
        TextField(
            prompt, text: Binding(get: { model.fieldText(of: property) }, set: { model.type($0, in: property) })
        )
        .textFieldStyle(.plain)
        .chromeFont(12)
        .foregroundStyle(chrome.text)
        .focused($focused)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 5).fill(focused ? chrome.control : chrome.hover.opacity(0.5)))
        .onSubmit(save)
        .onChange(of: focused) { if !focused { save() } }
    }

    private func save() { model.commit(property.key, in: session) }
}

/// A date without a time: the day as text in the form of the locale (`1. 1. 2027`) in the look of the other fields.
/// A click opens the date picker of the due date of a task (no repeat, no time); typing a day is allowed too, and
/// text that is not a day is dropped. The note keeps `YYYY-MM-DD`.
private struct DateField: View {
    let text: String
    let field: CommitField
    let commit: (String) -> Void
    @State private var picking = false
    @Environment(\.chrome) private var chrome

    private var day: TaskDate? { TaskDate(text) }

    var body: some View {
        field
            .overlay(alignment: .trailing) {
                Button {
                    picking = true
                } label: {
                    AppIconView(.calendar, size: 11).foregroundStyle(chrome.faint)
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
                // The panel reads its colors in its own body: the popover must set the palette around it.
                .solidPopover()
            }
    }
}

/// The date picker of the due date of a task (`DatePickerPanel`), without time and without repeat: a property, the day
/// of a journal entry.
struct PropertyDatePopover: View {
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
            .onAppear { model.onCancel = { dismiss() } }
    }
}

/// The items of a list: chips with a × and a field that adds one (commas split several).
private struct ChipsEditor: View {
    let key: String
    let items: [String]
    let isTags: Bool
    let model: NotePropertiesModel
    let session: VaultSession
    let change: ([String]) -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        ChipFlow(spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(spacing: 3) {
                    Text(verbatim: isTags ? "#\(item)" : item).lineLimit(1)
                    AppIconButton(.close, label: "Remove \(item)", size: .small) {
                        var rest = items
                        rest.remove(at: index)
                        change(rest)
                    }
                }
                .chromeFont(11.5)
                .foregroundStyle(isTags ? chrome.accentText : chrome.text)
                .padding(.leading, 6)
                .padding(.trailing, 3)
                .padding(.vertical, 2)
                .background(Capsule().fill(isTags ? chrome.accentSoft : chrome.control))
            }
            TextField("Add", text: Binding(get: { model.itemText(of: key) }, set: { model.typeItem($0, in: key) }))
                .textFieldStyle(.plain)
                .chromeFont(11.5)
                .frame(width: 52)
                .padding(.vertical, 2)
                .onSubmit { model.commitItem(key, in: session) }
        }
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
    fileprivate let kind: NewPropertyKind
    let existing: Set<String>
    let add: (String) -> Void
    let cancel: () -> Void
    @State private var key = ""
    @FocusState private var focused: Bool
    @Environment(\.chrome) private var chrome

    private var trimmed: String { key.trimmingCharacters(in: .whitespaces) }
    private var problem: LocalizedStringKey? {
        switch NewPropertyKind.problem(of: key, existing: Array(existing)) {
        case .exists: "A property with this name exists."
        case .unusable: "This name cannot be used."
        case .empty, nil: nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                AppIconView(kind.symbol, size: 12).foregroundStyle(chrome.muted)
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
                    AppIconView(.closeCircle, size: 12).foregroundStyle(chrome.faint)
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
