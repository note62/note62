import EditorKit
import Foundation
import IndexKit
import VaultKit

/// The content of a daily note that is created, and where the caret goes in it (docs/09, "Denní poznámka").
/// A pure function of the title and the rendered template, so the rules are tested without windows.
struct DailyNoteStart: Equatable {
    /// The text to write.
    var text: String
    /// Where the caret goes when the note is opened to be written in.
    var caret: CaretTarget

    /// - Parameters:
    ///   - title: the title of the note (the date by the daily format).
    ///   - template: the rendered template of the daily notes, `nil` without one.
    ///   - forWriting: the note is opened in the editor right away (not created in the background by a capture).
    static func make(title: String, template: RenderedTemplate?, forWriting: Bool) -> DailyNoteStart {
        if let template {
            // The caret goes to `{{cursor}}`, else to the end of the text the template put in.
            return DailyNoteStart(
                text: NoteText.normalized(template.text), caret: template.cursorLine.map { .line(DiskLine($0)) } ?? .end
            )
        }
        // The date, an empty line and an empty line to write on, where the caret stands. The file keeps both empty
        // lines as they are (the first save normalizes the end of the text, the caret has moved on by then).
        guard forWriting else { return DailyNoteStart(text: NoteText.normalized("# \(title)\n"), caret: .end) }
        return DailyNoteStart(text: "# \(title)\n\n", caret: .end)
    }

    /// The start with the stable ID of the new note (docs/02, "New notes"); the caret line moves past the lines it adds.
    func withStableID(_ id: UUID = UUID()) -> DailyNoteStart {
        var caret = caret
        if case .line(let line) = caret {
            caret = .line(DiskLine(StableNoteID.line(line.value, inNewNote: text, id: id)))
        }
        return DailyNoteStart(text: StableNoteID.newNote(text, id: id), caret: caret)
    }
}
