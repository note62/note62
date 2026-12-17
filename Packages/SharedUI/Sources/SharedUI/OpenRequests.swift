import EditorKit

/// What a note that is about to open asks of the window besides being shown (a new daily note, docs/09). Not
/// observed: the window reads it when the note opens (`VaultSession.noteOpenCount` changes).
@MainActor
final class OpenRequests {
    /// Where the caret goes (and the keyboard with it) once the note at `path` is in the editor.
    var caret: (path: String, target: CaretTarget)?
    /// Goes up when a note was opened to be written in: the window shows the editor, whatever mode it was in.
    var editorCount = 0
}

extension VaultSession {
    var pendingCaret: (path: String, target: CaretTarget)? {
        get { openRequests.caret }
        set { openRequests.caret = newValue }
    }

    /// Counts the notes opened to be written in (a new daily note); a change of the mode follows it in the window.
    public var editorRequestCount: Int { openRequests.editorCount }
}
