import SharedUI
import SwiftUI
import TasksKit
import ThemeKit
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
        case .table: String(localized: "Table")
        case .kanban: String(localized: "Kanban")
        case .calendar: String(localized: "Calendar")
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

    /// The message of a failure of saving or renaming a view, `nil` for another error.
    private static func savingMessage(_ error: any Error) -> String? {
        switch error {
        case SavedViewError.exists: String(localized: "A view with this name exists.")
        case SavedViewError.notFound: String(localized: "The view no longer exists.")
        case ViewSaveError.changedOnDisk:
            String(localized: "The view was changed elsewhere since it was opened. Use Save As… to keep this version.")
        case ViewSaveError.missing:
            String(localized: "The view was deleted or renamed elsewhere. Use Save As… to save it again.")
        case ViewSaveError.unreadable, SavedViewError.nameMismatch:
            String(localized: "The file of the view cannot be read. Use Save As… to replace it.")
        case ViewSaveError.exists: String(localized: "A view with this name exists.")
        case ViewSaveError.invalidDefinition(let error):
            String(
                localized: """
                    The text of the view is not valid (line \(error.line), column \(error.column)): \
                    \(ViewBlockTexts.definitionErrorText(error.kind))
                    """)
        default: nil
        }
    }

    /// The question the save sheet asks when it is refused for a reason the user may overrule.
    static func question(_ error: ViewSaveError, closesTab: Bool) -> String {
        switch error {
        case .exists:
            if closesTab {
                String(localized: "A view with this name exists and is open in another tab, which closes. Replace it?")
            } else {
                String(localized: "A view with this name exists. Replace it?")
            }
        case .changedOnDisk: String(localized: "The view was changed elsewhere. Replace that version?")
        case .missing: String(localized: "The view was deleted or renamed elsewhere. Save it again?")
        case .unreadable: String(localized: "The file of the view cannot be read. Replace it?")
        case .invalidDefinition: message(error)
        }
    }

    static func message(_ error: any Error) -> String {
        if let text = savingMessage(error) ?? savedViewMessage(error) { return text }
        guard let error = error as? ViewEditError else {
            switch error as? VaultError {
            case .notFound?: return String(localized: "The note no longer exists.")
            default: return (error as NSError).localizedDescription
            }
        }
        return editMessage(error)
    }

    /// What went wrong with the file of a saved view, nil for any other error.
    private static func savedViewMessage(_ error: any Error) -> String? {
        switch error {
        case SavedViewError.unreadable:
            return String(localized: "The saved view was written by a newer version of Note62 and was not changed.")
        case SavedViewError.invalidName:
            return String(
                localized: """
                    The name cannot be empty or longer than 200 bytes, start with a dot, start or end with a space, \
                    or contain / \\ or control characters.
                    """)
        case SavedViewError.nameConflict:
            return String(localized: "Another view has the same name except for the letter case.")
        case SavedViewError.unsafePath:
            return String(localized: "The folder of the saved views is not a regular folder, so nothing was written.")
        default: return nil
        }
    }

    private static func editMessage(_ error: ViewEditError) -> String {
        switch error {
        case .stale:
            String(localized: "The note changed since the view was loaded. Nothing was written.")
        case .invalidFrontmatter(_, let line, _):
            String(localized: "The frontmatter of the note is not valid YAML (line \(line)). Nothing was written.")
        case .structuredValue(let key):
            String(localized: "The property “\(key)” holds a nested value, which a view cannot edit.")
        case .taskNotFound:
            String(localized: "The task was not found where it was. Nothing was written.")
        case .noteBeingLocked:
            String(localized: "The note is being locked, so nothing was written.")
        case .previewNotEditable:
            String(localized: "A later occurrence of a recurring task cannot be moved; move the task itself.")
        case .invalidKey, .cannotRepresent, .taskEditFailed, .unknownCard, .unknownLane:
            String(localized: "The change cannot be written to the note.")
        }
    }

    /// What the header says about the saving of a view: nothing for a view of the ribbon nobody touched.
    static func saveState(of model: ViewPanelModel) -> String? {
        if model.name == nil { return model.isNotSaved ? String(localized: "Not saved") : nil }
        return model.hasUnsavedChanges ? String(localized: "Unsaved changes") : nil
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
    /// The editor of the definition, while it is shown above the view.
    @State private var query: ViewQueryEditorModel?
    @State private var saving = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            if let query {
                ScrollView { ViewQueryEditor(query: query) }
                    .frame(maxHeight: 380)
                    .fixedSize(horizontal: false, vertical: true)
                Hairline()
            }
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
        .sheet(isPresented: $saving) { SaveViewSheet(session: session) }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: ViewText.symbol(of: model.definition.layout))
                .foregroundStyle(chrome.accent)
                .accessibilityHidden(true)
            Text(ViewText.title(of: model)).chromeFont(14, .semibold).lineLimit(1)
            if let state = ViewText.saveState(of: model) {
                Text(state)
                    .chromeFont(11)
                    .foregroundStyle(chrome.muted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(chrome.control, in: Capsule())
            }
            if model.isLoading { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
            if model.name != nil, model.hasUnsavedChanges {
                Button("Save") {
                    do {
                        try session.saveOpenView(as: model.name ?? "")
                    } catch {
                        model.report(error)
                    }
                }
                .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                .disabled(!model.canSave)
                .help(model.canSave ? Text("Save the changes of the view") : Text("The text of the view is not valid."))
            }
            Button(model.name == nil ? "Save View…" : "Save As…") { saving = true }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                .disabled(!model.canSave)
            Button {
                query = query == nil ? ViewQueryEditorModel(panel: model) : nil
            } label: {
                Label("Edit View", systemImage: "slider.horizontal.3")
            }
            .buttonStyle(AppButtonStyle(query == nil ? .secondary : .selected, palette: chrome))
            .help("Filters, sort and grouping of the view, and its text")
        }
        .padding(.horizontal, 16)
        .padding(.top, ContentMetrics.topInset)
        .padding(.bottom, 8)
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
