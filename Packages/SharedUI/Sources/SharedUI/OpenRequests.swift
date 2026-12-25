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
    /// The requests (and carets) of notes that wait for tabs of the phone which are not on screen (`OpenOwner`), by
    /// normalized path: jobs of several tabs can each leave one.
    var parkedEditors: [String: ParkedEditorRequest] = [:]
}

struct ParkedEditorRequest {
    let caret: CaretTarget
    var isWithdrawn = false
}

extension VaultSession {
    /// Shows a note the person has just made: in the editor whatever the default view mode is, with the caret (and the
    /// keyboard) in its text (docs/09). Every way to make a note opens it through here. A note of a tab of the phone
    /// that is not on screen keeps the request until the tab shows it. A new note gets a permanent tab; a daily
    /// note is opened like any other (`plainly`), in the temporary tab.
    public func openCreated(_ path: String, line: NoteLine? = nil, caret: CaretTarget = .end, plainly: Bool = false) {
        pendingCaret = (path, caret)
        let opened = noteOpenCount
        openRequests.editorCount += 1
        open(path, line: line, inNewTab: !plainly && abilities.showsTabs)
        guard noteOpenCount == opened else { return }
        if let owner = OpenOwner.current, !owner.isActive() {
            openRequests.parkedEditors[VaultPath.normalized(path)] = ParkedEditorRequest(caret: caret)
        } else if openNotePath.map(VaultPath.normalized) == VaultPath.normalized(path) {
            // Made again under the path of the open note: it is a new note all the same.
            noteOpenCount += 1
        } else {
            openRequests.editorCount -= 1
        }
    }

    /// Keeps the request of a parked note with that note: a note that opens before it must not take it.
    func settleParkedEditorRequest(opening path: String) {
        let opened = VaultPath.normalized(path)
        if let parked = openRequests.parkedEditors.removeValue(forKey: opened) {
            if parked.isWithdrawn { openRequests.editorCount += 1 }
            pendingCaret = (path, parked.caret)
        }
        for (other, parked) in openRequests.parkedEditors where !parked.isWithdrawn {
            openRequests.editorCount -= 1
            openRequests.parkedEditors[other]?.isWithdrawn = true
        }
    }

    var pendingCaret: (path: String, target: CaretTarget)? {
        get { openRequests.caret }
        set { openRequests.caret = newValue }
    }

    /// Counts the notes opened to be written in (a new daily note); a change of the mode follows it in the window.
    public var editorRequestCount: Int { openRequests.editorCount }
}
