import EditorKit
import Foundation
import VaultKit

import enum SyncKit.Diff3

extension OpenNote {
    /// Another part of the app (a view, a link refactor, a task notification) changed the note while it is open and
    /// the user has typed: that change is merged into the text of the editor, no question is asked. `false` when it
    /// was not the app's own write, nothing is unsaved (the editor takes the file as it is) or the two changes
    /// overlap (the user decides). `disk` is what the editor shows of the file (the body only for the desk), `file`
    /// its content, which is what the vault remembers of the app's writes.
    func absorbOwnChange(_ disk: String, file: String) -> Bool {
        guard isPlain, editor.conflict == nil, editor.isDirty, vault.ownWrites.contains(file, at: path) else {
            return false
        }
        // `vault.ownWrites` holds the saves of this editor too. An older one that somebody restored is a change of
        // somebody else, not an edit of another part of the app.
        guard !editorSaves.contains(disk, at: path), !pendingSaves.contains(Array(normalizedText(disk).utf8))
        else { return false }
        let local = editor.text
        // The editor shows the file with what it prepares (the stable ID): the base and the other change get it too,
        // so that an ID added at the top does not collide with a change of the first lines.
        let base = normalizedText(editor.prepared(editor.baseline))
        let ours = normalizedText(local)
        let theirs = normalizedText(editor.prepared(disk))
        let merge = Diff3.merge(base: Data(base.utf8), local: Data(ours.utf8), remote: Data(theirs.utf8))
        guard case .merged(let data) = merge, var merged = String(data: data, encoding: .utf8) else { return false }
        // The trailing newlines are the editor's own (none, or blank lines the user is typing on), not the file's.
        while merged.hasSuffix("\n") { merged.removeLast() }
        merged += String(local.reversed().prefix { $0 == "\n" })
        return editor.absorbOwnChange(disk: disk, merged: merged)
    }
}
