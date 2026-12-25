import Observation

/// Renaming an item in place, where its name is shown (docs/09): a double-click starts it, Return confirms and Esc
/// cancels. The checks and the repair of links are those of the rename dialog: the text goes to a ``RefactorModel``,
/// and the dialog takes over when there is something to show.
@MainActor
@Observable
public final class InlineRenameModel {
    /// The places whose name turns into a field. The same item can be shown in both.
    public enum Place: Sendable, Equatable {
        /// The row of the list of files.
        case tree
        /// The name above the note.
        case title
    }

    /// The rename being typed; its `name` is the text of the field.
    public private(set) var editing: RefactorModel?
    public private(set) var place = Place.tree
    @ObservationIgnored private weak var session: VaultSession?

    public nonisolated init() {}

    /// Whether a click starts a rename: the second click of a double-click, without the keys that build a selection.
    public nonisolated static func startsRename(clickCount: Int, extendsSelection: Bool) -> Bool {
        clickCount == 2 && !extendsSelection
    }

    public enum Start: Equatable {
        case editing
        /// The item is locked (or holds a locked one): the user is asked to unlock first.
        case needsUnlock
        /// Nothing to rename here.
        case refused
    }

    public func begin(_ path: String, at place: Place, in session: VaultSession) -> Start {
        if path.isEmpty { return .refused }
        if session.needsUnlock(toChange: path) { return .needsUnlock }
        // A file that opens in another app is there on the first click already: it is renamed from the menu only.
        guard session.root.item(at: path)?.opensInAnotherApp != true, let model = session.renameModel(for: path) else {
            return .refused
        }
        self.session = session
        self.place = place
        editing = model
        return .editing
    }

    /// The rename whose field is shown for `path` at `place`.
    public func model(for path: String, at place: Place, in session: VaultSession) -> RefactorModel? {
        guard let editing, editing.path == path, self.place == place, self.session === session else { return nil }
        return editing
    }

    public func cancel() {
        editing = nil
    }

    /// Return: renames. An unchanged name just closes the field and an empty one keeps it open (the dialog's button is
    /// disabled then).
    ///
    /// - Returns: the rename the dialog has to show (links are about to change, or it failed); `nil` otherwise.
    public func commit() async -> RefactorModel? {
        guard let model = editing else { return nil }
        guard model.canSubmit else {
            if !model.name.allSatisfy(\.isWhitespace) { editing = nil }
            return nil
        }
        editing = nil
        await model.submit()
        switch model.phase {
        case .preview, .failed: return model
        default: return nil
        }
    }

    /// The field of `model` lost the keyboard (a click elsewhere): as ``commit()``, but an empty name is given up.
    /// A field that was closed meanwhile does nothing, not even to the rename that came after it.
    public func focusLost(of model: RefactorModel) async -> RefactorModel? {
        guard editing === model else { return nil }
        if !model.canSubmit {
            editing = nil
            return nil
        }
        return await commit()
    }
}
