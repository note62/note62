import EditorKit
import VaultKit

/// What a note that is about to open asks of the window besides being shown (a new daily note, docs/09). Not
/// observed: the window reads it when the note opens (`VaultSession.noteOpenCount` changes).
@MainActor
final class OpenRequests {
    /// Where the caret goes (and the keyboard with it) once the note at `path` is in the editor.
    var caret: (path: String, target: CaretTarget)?
    /// Goes up when a note was opened to be written in: the window shows the editor, whatever mode it was in.
    var editorCount = 0
    /// The request of a note that waits for a tab of the phone which is not on screen (`OpenOwner`). `isWithdrawn`:
    /// another note opened first, so the request was taken back until this one opens.
    var parkedEditor: (path: String, isWithdrawn: Bool)?
}

extension VaultSession {
    /// Keeps the request of a parked note with that note: a note that opens before it must not take it.
    func settleParkedEditorRequest(opening path: String) {
        guard let parked = openRequests.parkedEditor else { return }
        if VaultPath.normalized(path) == VaultPath.normalized(parked.path) {
            if parked.isWithdrawn { openRequests.editorCount += 1 }
            openRequests.parkedEditor = nil
        } else if !parked.isWithdrawn {
            openRequests.editorCount -= 1
            openRequests.parkedEditor = (parked.path, true)
        }
    }

    var pendingCaret: (path: String, target: CaretTarget)? {
        get { openRequests.caret }
        set { openRequests.caret = newValue }
    }

    /// Counts the notes opened to be written in (a new daily note); a change of the mode follows it in the window.
    public var editorRequestCount: Int { openRequests.editorCount }
}
