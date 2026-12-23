import Foundation
import Observation
import ViewsKit

/// What is being typed in a field outside the editor (the text of a task, a cell of a table). A field that goes away
/// with its view reports no loss of focus, so while something is typed the session holds it and writes it before the
/// window leaves what is shown.
@MainActor
@Observable
public final class FieldEdit {
    public var text = ""
    /// Something is typed and not written yet. It turns false also when the session writes it, so the field can
    /// end its edit.
    public private(set) var isActive = false
    /// How the last ``commit()`` ended: `false` when the text was not stored; `nil` when there was none since the
    /// typing started or was abandoned.
    @ObservationIgnored public private(set) var stored: Bool?
    @ObservationIgnored private var write: (@MainActor (String) -> Bool)?
    @ObservationIgnored private weak var session: VaultSession?

    public init() {}

    public func begin(in session: VaultSession, write: @escaping @MainActor (String) -> Bool) {
        cancel()
        self.write = write
        self.session = session
        session.fieldEdits.append(self)
        isActive = true
    }

    /// Writes what is typed, once.
    public func commit() {
        let write = write
        cancel()
        stored = write?(text)
    }

    /// The field wrote the text itself, or the typing was abandoned.
    public func cancel() {
        session?.fieldEdits.removeAll { $0 === self }
        write = nil
        stored = nil
        isActive = false
    }
}

extension TaskViewModel {
    /// Starts the inline edit of the text of a task.
    public func beginTextEdit(of row: TaskViewRow, in edit: FieldEdit) {
        edit.text = row.task.text
        edit.begin(in: session) { typed in
            let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text != row.task.text else { return true }
            self.setText(text, of: row)
            return true
        }
    }
}

extension ViewPanelModel {
    /// Keeps the text of a cell that is being edited, to be written when the window leaves the view. `row` and
    /// `value` are what the edit started from.
    public func beginCellEdit(
        _ edit: FieldEdit, row: TableRow, column: String, value: ViewValue, in session: VaultSession
    ) {
        edit.begin(in: session) { text in
            guard text != value.editText(locale: self.locale) else { return true }
            return self.accepts(text, inColumn: column) && self.setCellNow(row: row, column: column, text: text)
        }
    }
}
