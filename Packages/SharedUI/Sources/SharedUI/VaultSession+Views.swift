import Foundation
import VaultKit
import ViewsKit

/// A saved view in the sidebar (docs/18). A file this version cannot read is listed, so the user sees it is
/// there, but it cannot be opened.
public struct SavedViewItem: Identifiable, Hashable, Sendable {
    public let name: String
    public let isReadable: Bool

    public var id: String { name }
}

/// The kinds of new views the app offers, with a definition to start from.
public enum NewViewKind: String, CaseIterable, Sendable {
    case table
    case noteBoard
    case taskBoard
    case calendar

    /// The body of the `view` block the new view starts with; the user edits it.
    public var template: String {
        switch self {
        case .table: "type: table\ncolumns: [title, status, due]\nsort: modified desc"
        case .noteBoard: "type: kanban\nitems: notes\nby: status"
        case .taskBoard: "type: kanban\nitems: tasks"
        case .calendar: "type: calendar"
        }
    }
}

/// Views (docs/18): opening, creating and saving them. The model of an open view is ``ViewPanelModel``.
extension VaultSession {
    // MARK: Saved views

    /// Reads the list of `.note62/views` again.
    public func refreshSavedViews() {
        let vault = vault
        Task { [weak self] in
            let listed = await Task.detached(priority: .utility) { () -> [SavedViewItem] in
                let entries = (try? SavedViewStore(vault: vault).list()) ?? []
                return entries.map { entry in
                    var readable = false
                    if case .success(let view) = entry.view, case .success = view.parsedDefinition() { readable = true }
                    return SavedViewItem(name: entry.name, isReadable: readable)
                }
            }.value
            self?.savedViews = listed
        }
    }

    // MARK: Opening

    /// Shows the saved view `name` in the middle column. Does nothing when it cannot be read.
    public func openSavedView(_ name: String) {
        guard let saved = try? SavedViewStore(vault: vault).load(name: name),
            case .success(let definition) = saved.parsedDefinition()
        else { return }
        show(ViewPanelModel(vault: vault, index: index, definition: definition, name: name, now: now))
    }

    /// Shows a new view made from `kind`.
    public func openNewView(_ kind: NewViewKind) {
        openNewView(definition: kind.template)
    }

    /// Shows a new view made from the body of a `view` block. Returns what is wrong with it (nothing is shown then).
    @discardableResult
    public func openNewView(definition text: String) -> ViewDefinitionError? {
        switch ViewDefinition.parse(block: text) {
        case .failure(let error):
            return error
        case .success(let definition):
            show(ViewPanelModel(vault: vault, index: index, definition: definition, now: now))
            return nil
        }
    }

    private func show(_ model: ViewPanelModel) {
        // A note being edited is written before the view takes its place.
        openNote?.flushNow()
        openAttachmentPath = nil
        openView = model
        selection = nil
        Task { await model.reload() }
    }

    public func closeView() {
        openView = nil
    }

    func refreshOpenView() {
        guard let model = openView else { return }
        // The index may have been opened after the view was.
        model.index = index
        Task { await model.reload() }
    }

    // MARK: Saving

    /// Saves the open view under `name`; an existing view of that name is replaced.
    /// - Throws: ``SavedViewError``, or a `VaultError`.
    public func saveOpenView(as name: String) throws {
        guard let model = openView else { return }
        try SavedViewStore(vault: vault).save(SavedView(name: name, definition: model.definition))
        model.didSave(as: name)
        refreshSavedViews()
    }

    public func deleteSavedView(_ name: String) throws {
        try SavedViewStore(vault: vault).delete(name: name)
        if openView?.name == name { openView?.name = nil }
        refreshSavedViews()
    }
}
