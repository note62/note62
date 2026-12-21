import EditorKit
import Foundation
import IndexKit
import MarkdownKit
import VaultKit

/// The stable ID an open note shows and saves (docs/02, "Stable note ID"): the ID the note has, whatever its value,
/// else a random one chosen when the note is opened. The editor has it from the start (``EditorSession/prepare``), so
/// nothing about it is an edit: opening writes nothing, and a note without an ID gets it with the first save after an
/// edit of the user. A save puts the last ID back when the user deleted or emptied it
/// (``EditorSession/repairForSave()``); an ID the user changed stays.
@MainActor
final class StableIDPreparation {
    /// The last ID the text had, else a random one: what a text without an ID takes.
    private(set) var id = UUID().uuidString.lowercased()

    func prepare(_ text: String) -> String {
        if case .valid(let own) = NoteIdentity.state(in: text) {
            id = own
            return text
        }
        return NoteIdentity.settingID(id, in: text) ?? text
    }
}

extension OpenNote {
    /// Whether the file is a note (`.md`, also a locked one): diagram sources and data files get no ID.
    nonisolated static func takesStableID(_ path: String) -> Bool {
        String(path.dropLast(lockedSuffix(of: path).count)).lowercased().hasSuffix(".md")
    }

    /// A save of an editor that does not show the ID (the quick note desk): what it stores and what the file is
    /// expected to be. A note the save creates gets a random ID (docs/02, "New notes"); the file may then differ from
    /// what the editor knows only by that ID, which counts as no change, and the note keeps it. A note without an ID
    /// that is already there gets none.
    nonisolated static func hiddenIDWrite(
        _ text: String, expected: String, vault: Vault, path: String
    ) -> (text: String, expected: String) {
        guard takesStableID(path) else { return (text, expected) }
        let disk: String
        do {
            disk = try vault.readNote(at: path)
        } catch VaultError.notFound {
            guard expected.isEmpty, !StableNoteID.hasID(text) else { return (text, expected) }
            return (StableNoteID.newNote(text), expected)
        } catch {
            return (text, expected)
        }
        let onlyTheID =
            disk != expected && !StableNoteID.hasID(expected)
            && NoteIdentity.visibleText(NoteText.withLineFeeds(disk)) == NoteText.withLineFeeds(expected)
        let base = onlyTheID ? disk : expected
        return (StableNoteID.keepingID(of: base, in: text), base)
    }
}
