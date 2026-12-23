import SharedUI
import SwiftUI
import TasksKit
import ThemeKit

// "Properties and Information…" of the open note on the iPhone and the iPad (docs/09): the two sections of the Note
// tab of the Mac as a form. What is shown and changed is the shared logic of the Mac (`NotePropertiesModel`).

extension View {
    /// Shows the properties and the information of the open note while `isPresented` is set.
    func noteProperties(_ isPresented: Binding<Bool>, in session: VaultSession) -> some View {
        modifier(NotePropertiesPresentation(session: session, isPresented: isPresented))
    }
}

private struct NotePropertiesPresentation: ViewModifier {
    let session: VaultSession
    @Binding var isPresented: Bool
    /// The link to open once the sheet is gone, so a heading of the note can be shown.
    @State private var link: String?
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented, onDismiss: open) {
                NotePropertiesSheet(session: session) { target in
                    link = target
                    isPresented = false
                }
            }
            // Another note, no note (it was locked or deleted): what the sheet shows is not of this note any more.
            .onChange(of: session.openNote?.path) { isPresented = false }
    }

    private func open() {
        guard let target = link else { return }
        link = nil
        if let url = URL(string: target), url.scheme == "http" || url.scheme == "https" {
            openURL(url)
        } else {
            session.openLink(written: target)
        }
    }
}

private struct NotePropertiesSheet: View {
    let session: VaultSession
    /// Closes the sheet, and opens the link when there is one.
    let close: (String?) -> Void
    @State private var model = NotePropertiesModel()
    @State private var adding: NewPropertyKind?
    @State private var newName = ""
    @FocusState private var focus: PropertyFocus?
    @Environment(\.themePalette) private var palette
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            Form {
                properties
                NoteInformationSection(session: session)
            }
            .navigationTitle("Properties and Information")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        model.commitAll(in: session)
                        close(nil)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationSizing(.form)
        // The first reading is at once, a change of the text (undo, sync) is followed.
        // The sheet stays with the note it was opened for, also while it is closing after another one took its place.
        .onChange(of: session.openNote?.text, initial: true) {
            if model.notePath == nil || model.notePath == session.openNote?.path { model.read(session.openNote) }
        }
        // Leaving a field writes it; so does leaving the sheet or the app.
        .onChange(of: focus) { old, _ in
            switch old {
            case .value(let key): model.commit(key, in: session)
            case .chip(let key): model.commitItem(key, in: session)
            case .newName, nil: break
            }
        }
        .onChange(of: scenePhase) { if scenePhase != .active { model.commitAll(in: session) } }
        .onDisappear { model.commitAll(in: session) }
    }

    @ViewBuilder private var properties: some View {
        Section {
            switch model.state {
            case .invalid(let message, let line):
                notice("The frontmatter is not valid YAML (line \(line)): \(message). Fix it in the editor.")
            default:
                if model.state.isReadOnly {
                    notice(
                        "The frontmatter is written as a flow mapping ({…}), so it is shown here but not edited. Edit it in the editor."
                    )
                } else if model.isRefused {
                    notice(
                        "The change was not saved: it would have damaged other properties. Edit the frontmatter in the editor."
                    )
                }
                if model.state.properties.isEmpty && adding == nil {
                    notice("This note has no properties.")
                }
                ForEach(model.state.properties) { property in
                    row(property)
                }
                if !model.state.isReadOnly {
                    if let kind = adding {
                        newProperty(kind)
                    } else {
                        addMenu
                    }
                }
            }
        } header: {
            Text("Properties")
        }
    }

    private func notice(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.footnote).foregroundStyle(palette.muted)
    }

    private func row(_ property: Property) -> some View {
        let isReadOnly = model.state.isReadOnly
        return PropertyEditor(
            property: property, model: model, session: session, focus: $focus, openLink: { close($0) }
        )
        .disabled(isReadOnly)
        .swipeActions(edge: .trailing) {
            if !isReadOnly {
                Button(role: .destructive) {
                    model.remove(property.key, in: session)
                } label: {
                    Label("Remove Property", icon: .trash)
                }
            }
        }
        .accessibilityAction(named: Text("Remove Property")) {
            if !isReadOnly { model.remove(property.key, in: session) }
        }
    }

    private var addMenu: some View {
        Menu {
            ForEach(NewPropertyKind.allCases) { kind in
                Button {
                    newName = ""
                    adding = kind
                    focus = .newName
                } label: {
                    Label(kind.title, icon: kind.symbol)
                }
            }
        } label: {
            Label("Add Property", icon: .add)
        }
    }

    @ViewBuilder private func newProperty(_ kind: NewPropertyKind) -> some View {
        let problem = NewPropertyKind.problem(of: newName, existing: model.state.properties.map(\.key))
        VStack(alignment: .leading, spacing: 4) {
            Label {
                TextField("Name of the property", text: $newName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .newName)
                    .onSubmit { add(kind) }
            } icon: {
                AppIconView(kind.symbol).foregroundStyle(palette.muted)
            }
            switch problem {
            case .exists: notice("A property with this name exists.")
            case .unusable: notice("This name cannot be used.")
            case .empty, nil: EmptyView()
            }
        }
        HStack {
            Button("Cancel", role: .cancel) { adding = nil }
            Spacer()
            Button("Add") { add(kind) }.disabled(problem != nil)
        }
        .buttonStyle(.borderless)
    }

    private func add(_ kind: NewPropertyKind) {
        guard NewPropertyKind.problem(of: newName, existing: model.state.properties.map(\.key)) == nil else { return }
        model.add(kind, named: newName, in: session)
        adding = nil
    }
}

/// The field that has the keyboard.
private enum PropertyFocus: Hashable {
    case value(String)
    case chip(String)
    case newName
}

/// One property with the editor of its type.
private struct PropertyEditor: View {
    let property: Property
    let model: NotePropertiesModel
    let session: VaultSession
    var focus: FocusState<PropertyFocus?>.Binding
    let openLink: (String) -> Void
    @Environment(\.themePalette) private var palette

    var body: some View {
        switch property.value {
        case .text:
            labeled { field("Empty") }
        case .number:
            labeled { field("0").keyboardType(.numbersAndPunctuation) }
        case .date(let text):
            labeled {
                HStack {
                    field("Date").keyboardType(.numbersAndPunctuation)
                    DayButton(day: TaskDate(text)) { picked in
                        model.set(.date(picked.description), for: property.key, in: session)
                    }
                }
            }
        case .dateTime:
            labeled { field("Date").keyboardType(.numbersAndPunctuation) }
        case .bool(let flag):
            Toggle(
                property.key,
                isOn: Binding(get: { flag }, set: { model.set(.bool($0), for: property.key, in: session) }))
        case .list(let items):
            chips(items, isTags: false)
        case .tags(let items):
            chips(items, isTags: true)
        case .link(let text):
            labeled {
                HStack {
                    field("Link").keyboardType(.URL)
                    Button {
                        model.commit(property.key, in: session)
                        let written = model.state.properties.first { $0.key == property.key }
                        openLink(model.fieldText(of: written ?? property))
                    } label: {
                        AppIconView(.arrowUpRight)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(Text("Open the link"))
                    .disabled(text.isEmpty)
                }
            }
        case .unsupported(let text):
            labeled { Text(text).foregroundStyle(palette.muted) }
        }
    }

    private func labeled(@ViewBuilder _ content: () -> some View) -> some View {
        LabeledContent {
            content()
        } label: {
            Text(property.key).foregroundStyle(palette.muted)
        }
    }

    private func field(_ placeholder: LocalizedStringKey) -> some View {
        TextField(
            placeholder,
            text: Binding(get: { model.fieldText(of: property) }, set: { model.type($0, in: property) })
        )
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .multilineTextAlignment(.trailing)
        .focused(focus, equals: .value(property.key))
        .onSubmit { model.commit(property.key, in: session) }
        .accessibilityLabel(Text(property.key))
    }

    private func chips(_ items: [String], isTags: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(property.key).foregroundStyle(palette.muted)
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack {
                    Text(verbatim: isTags ? "#\(item)" : item)
                        .foregroundStyle(isTags ? palette.accentText : palette.text)
                    Spacer()
                    Button {
                        var rest = items
                        rest.remove(at: index)
                        set(rest, isTags: isTags)
                    } label: {
                        AppIconView(.close)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(Text("Remove \(item)"))
                }
                .frame(minHeight: 32)
            }
            TextField(
                "Add",
                text: Binding(
                    get: { model.itemText(of: property.key) }, set: { model.typeItem($0, in: property.key) })
            )
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused(focus, equals: .chip(property.key))
            .onSubmit { model.commitItem(property.key, in: session) }
        }
    }

    private func set(_ items: [String], isTags: Bool) {
        model.set(isTags ? .tags(items) : .list(items), for: property.key, in: session)
    }
}

/// The button that picks a day in a calendar.
private struct DayButton: View {
    let day: TaskDate?
    let pick: (TaskDate) -> Void
    @State private var picking = false
    @State private var selection = Date()

    var body: some View {
        Button {
            selection =
                day.flatMap {
                    Self.calendar.date(from: DateComponents(year: $0.year, month: $0.month, day: $0.day, hour: 12))
                } ?? Date()
            picking = true
        } label: {
            AppIconView(.calendar)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text("Pick a date"))
        .popover(isPresented: $picking) {
            NavigationStack {
                ScrollView {
                    DatePicker("Date", selection: $selection, displayedComponents: .date)
                        .datePickerStyle(.graphical)
                        .environment(\.calendar, Self.calendar)
                        .padding()
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { picking = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            picking = false
                            if let picked = TaskDate(selection, in: Self.calendar.timeZone) { pick(picked) }
                        }
                    }
                }
            }
            .frame(minWidth: 320, minHeight: 420)
        }
    }

    /// The note writes Gregorian days, whatever the calendar of the device is.
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = .current
        return calendar
    }
}

/// The rows of the Information section of the Mac.
private struct NoteInformationSection: View {
    let session: VaultSession
    @State private var info: NoteInfo?
    @State private var counts = TextCounts()
    @Environment(\.themePalette) private var palette

    var body: some View {
        Section {
            if let info {
                row("Path", Text(verbatim: info.path))
                row("Created", date(info.created))
                row("Modified", date(info.modified))
                row("Size", size(info.size))
                row("Words", Text(verbatim: counts.words.formatted()))
                row("Characters", Text(verbatim: counts.characters.formatted()))
                row("Lines", Text(verbatim: counts.lines.formatted()))
                row("Encryption", encryption(info))
            }
        } header: {
            Text("Information")
        }
        .task(id: session.openNote?.text) {
            guard let text = session.openNote?.text else { return }
            let counted = await Task.detached(priority: .utility) { TextCounts(of: text) }.value
            guard !Task.isCancelled else { return }
            counts = counted
        }
        // The dates and the size are read again when the note was saved.
        .task(id: "\(session.openNote?.path ?? "")|\(String(describing: session.openNote?.status))") {
            info = session.openNote.map { session.noteInfo(for: $0.path) }
        }
    }

    private func row(_ title: LocalizedStringKey, _ value: Text) -> some View {
        LabeledContent {
            value.textSelection(.enabled)
        } label: {
            Text(title)
        }
        .accessibilityElement(children: .combine)
    }

    private func date(_ value: Date?) -> Text {
        guard let value else { return Text("Unknown") }
        return Text(value, format: .dateTime.day().month().year().hour().minute())
    }

    private func size(_ bytes: Int64?) -> Text {
        guard let bytes else { return Text("Unknown") }
        return Text(verbatim: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
    }

    private func encryption(_ info: NoteInfo) -> Text {
        switch session.encryption(of: info) {
        case .notEncrypted: Text("Not encrypted")
        case .unlocked: Text("Encrypted, unlocked")
        case .encrypted: Text("Encrypted")
        }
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
