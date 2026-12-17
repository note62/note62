import Foundation
import VaultKit

extension VaultSession {
    /// Saves what is typed in the editor of the notes `paths`, before a tool of an agent moves or deletes them (docs/08).
    /// The text then goes with the note and no editor is left that would write the note back to its old place. A
    /// note whose editor has a conflict that is not settled keeps the file as it is (`OpenNote.flushNow`).
    func settleBeforeAgentWrite(_ paths: [String]) {
        let keys = Set(paths.map(VaultPath.normalized))
        if let open = openNote, keys.contains(VaultPath.normalized(open.path)) { open.flushNow() }
        for kept in unsavedClosedNotes where keys.contains(VaultPath.normalized(kept.path)) { kept.flushNow() }
        unsavedClosedNotes.removeAll { !$0.isDirty }
    }
}
