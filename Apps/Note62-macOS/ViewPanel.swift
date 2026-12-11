import SharedUI
import SwiftUI
import TasksKit
import UniformTypeIdentifiers
import VaultKit
import ViewsKit

/// What is dragged in a view: a card of a board or a task of the calendar (its identity, docs/07).
struct ViewDragItem: Codable, Transferable {
    let id: String
    /// The vault the item comes from: ids are paths, so a view of another vault must not accept it.
    let vault: UUID
    /// What the source view showed when the drag started (`ViewPanelModel.dragSnapshot()`): the drop builds its
    /// edit from it, so a change of the note during the drag is refused, not overwritten.
    let snapshot: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }
}

/// Texts of the views (docs/18) that are not literals in a view.
@MainActor
enum ViewText {
    static func title(of model: ViewPanelModel) -> String {
        if let name = model.name { return name }
        return switch model.definition.layout {
        case .table: String(localized: "New Table")
        case .kanban: String(localized: "New Board")
        case .calendar: String(localized: "New Calendar")
        }
    }

    static func symbol(of layout: ViewLayout) -> String {
        switch layout {
        case .table: "tablecells"
        case .kanban: "rectangle.split.3x1"
        case .calendar: "calendar"
        }
    }

    static func symbol(of kind: NewViewKind) -> String {
        switch kind {
        case .table: "tablecells"
        case .noteBoard, .taskBoard: "rectangle.split.3x1"
        case .calendar: "calendar"
        }
    }

    static func title(of kind: NewViewKind) -> String {
        switch kind {
        case .table: String(localized: "New Table")
        case .noteBoard: String(localized: "New Board of Notes")
        case .taskBoard: String(localized: "New Board of Tasks")
        case .calendar: String(localized: "New Calendar")
        }
    }

    static func lane(_ id: String?, by grouping: KanbanGrouping) -> String {
        guard let id else { return String(localized: "No value") }
        if case .state = grouping {
            switch id {
            case "open": return String(localized: "Open")
            case "in-progress": return String(localized: "In Progress")
            case "done": return String(localized: "Done")
            case "cancelled": return String(localized: "Cancelled")
            default: break
            }
        }
        return id
    }

    static func message(_ error: any Error) -> String {
        switch error {
        case SavedViewError.unreadable:
            return String(localized: "The saved view was written by a newer version of Note62 and was not changed.")
        case SavedViewError.invalidName:
            return String(localized: "The name cannot be empty, start with a dot or contain / or \\.")
        case SavedViewError.nameConflict:
            return String(localized: "Another view has the same name except for the letter case.")
        case SavedViewError.unsafePath:
            return String(localized: "The folder of the saved views is not a regular folder, so nothing was written.")
        default: break
        }
        guard let error = error as? ViewEditError else {
            switch error as? VaultError {
            case .notFound?: return String(localized: "The note no longer exists.")
            default: return (error as NSError).localizedDescription
            }
        }
        return switch error {
        case .stale:
            String(localized: "The note changed since the view was loaded. Nothing was written.")
        case .invalidFrontmatter(_, let line, _):
            String(localized: "The frontmatter of the note is not valid YAML (line \(line)). Nothing was written.")
        case .structuredValue(let key):
            String(localized: "The property “\(key)” holds a nested value, which a view cannot edit.")
        case .taskNotFound:
            String(localized: "The task was not found where it was. Nothing was written.")
        case .previewNotEditable:
            String(localized: "A later occurrence of a recurring task cannot be moved; move the task itself.")
        case .invalidKey, .cannotRepresent, .taskEditFailed, .unknownCard, .unknownLane:
            String(localized: "The change cannot be written to the note.")
        }
    }

    static func message(_ failure: ViewPanelModel.LoadFailure) -> String {
        switch failure {
        case .noIndex: String(localized: "The index of the vault is not available, so the view cannot be built.")
        case .failed(let message): message
        }
    }

    static func date(_ date: TaskDate, style: Date.FormatStyle) -> String {
        var parts = DateComponents()
        parts.year = date.year
        parts.month = date.month
        parts.day = date.day
        parts.hour = 12
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.date(from: parts).map { $0.formatted(style) } ?? date.description
    }
}

/// A one point line in the color of the borders of the window.
struct Hairline: View {
    var vertical = false
    @Environment(\.chrome) private var chrome

    var body: some View {
        if vertical {
            Rectangle().fill(chrome.border).frame(width: 1)
        } else {
            Rectangle().fill(chrome.border).frame(height: 1)
        }
    }
}

/// The middle column when a view is open: its toolbar and the table, board or calendar.
struct ViewPanel: View {
    @Environment(\.chrome) private var chrome
    let session: VaultSession
    let model: ViewPanelModel

    @State private var editingDefinition = false
    @State private var saving = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            if let failure = model.actionFailure {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(chrome.dangerText)
                    Text(ViewText.message(failure)).lineLimit(2)
                    Spacer(minLength: 0)
                    Button("Dismiss") { model.dismissFailure() }.buttonStyle(.borderless)
                }
                .chromeFont(12)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(chrome.danger.opacity(0.12))
                Hairline()
            }
            content
        }
        .chromeFont(13)
        .foregroundStyle(chrome.text)
        .background(chrome.background)
        .sheet(isPresented: $editingDefinition) { ViewDefinitionSheet(model: model) }
        .sheet(isPresented: $saving) { SaveViewSheet(session: session) }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: ViewText.symbol(of: model.definition.layout))
                .foregroundStyle(chrome.accent)
                .accessibilityHidden(true)
            Text(ViewText.title(of: model)).chromeFont(14, .semibold).lineLimit(1)
            if model.hasUnsavedChanges {
                Text(model.name == nil ? "Not saved" : "Changed")
                    .chromeFont(11)
                    .foregroundStyle(chrome.muted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(chrome.control, in: Capsule())
            }
            if model.isLoading { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
            Button("Edit Definition…") { editingDefinition = true }
            Button(model.name == nil ? "Save View…" : "Save As…") { saving = true }
            if model.name != nil, model.hasUnsavedChanges {
                Button("Save") {
                    do {
                        try session.saveOpenView(as: model.name ?? "")
                    } catch {
                        model.report(error)
                    }
                }
            }
            Button {
                session.closeView()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("Close View")
            .accessibilityLabel(Text("Close View"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder private var content: some View {
        if let failure = model.loadFailure {
            ContentUnavailableView(
                "The view cannot be shown", systemImage: "exclamationmark.triangle",
                description: Text(ViewText.message(failure)))
        } else {
            switch model.result {
            case .table(let table)?: ViewTableView(session: session, model: model, table: table)
            case .kanban(let board)?: ViewKanbanView(session: session, model: model, board: board)
            case .calendar(let calendar)?: ViewCalendarView(session: session, model: model, calendar: calendar)
            case nil: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// The text of the definition (the body of a `view` block, docs/18), to read and change.
struct ViewDefinitionSheet: View {
    @Environment(\.chrome) private var chrome
    let model: ViewPanelModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var error: ViewDefinitionError?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Definition of the View").chromeFont(14, .semibold)
            Text("The same text as in a view block in a note. Lists go in brackets, filters are joined with “and”.")
                .chromeFont(12)
                .foregroundStyle(chrome.muted)
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .autocorrectionDisabled()
                .frame(minWidth: 460, minHeight: 200)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(chrome.border))
            if let error {
                Label(
                    "Line \(error.line), column \(error.column): \(error.description)",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .chromeFont(12)
                .foregroundStyle(chrome.danger)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    Task {
                        error = await model.setDefinition(text: text)
                        if error == nil { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .onAppear { text = model.definitionText }
    }
}

/// The name of a view to save.
struct SaveViewSheet: View {
    @Environment(\.chrome) private var chrome
    let session: VaultSession
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var failure: String?
    /// The name is taken by another view; the next save replaces it.
    @State private var replacing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save View").chromeFont(14, .semibold)
            TextField("Name", text: $name)
                .frame(minWidth: 320)
                .onSubmit { save() }
                .onChange(of: name) { replacing = false }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill").chromeFont(12).foregroundStyle(
                    chrome.danger)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(replacing ? "Replace" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .onAppear { name = session.openView?.name ?? "" }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        do {
            try session.saveOpenView(as: trimmed, replacing: replacing)
            dismiss()
        } catch ViewSaveError.exists {
            replacing = true
            failure = String(localized: "A view with this name exists. Replace it?")
        } catch {
            failure = ViewText.message(error)
        }
    }
}
