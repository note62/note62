import Foundation
import VaultKit

/// Writes the edits of a view into the notes of a vault (docs/18). Every note is read, changed as text and written
/// back atomically with ``Vault/replaceNoteKeepingForm(_:at:ifUnchangedFrom:)``, which writes only while the note is
/// still the text that was read (otherwise ``VaultError/conflict(_:)``); a note that does not change is not written.
///
/// A note keeps the form it has (docs/01): a BOM and CRLF line endings stay, a line that an edit adds gets the
/// ending that most lines of the note have. The note ends with one final newline (unless it had none and the text
/// has none); everything else in it stays as it was.
public struct ViewEditor: Sendable {
    public let vault: Vault

    public init(vault: Vault) {
        self.vault = vault
    }

    /// The text of a note after an edit; pure, nothing is read or written.
    public static func apply(_ edit: ViewEdit, to text: String) throws -> String {
        switch edit {
        case .setProperty(_, let key, let value, let expected):
            return try FrontmatterEditor.set(value, forKey: key, expected: expected, in: text)
        case .updateTask(let path, let line, let source, let change):
            return try TaskLineEditor.apply(change, line: line, expectedSource: source, path: path, to: text)
        }
    }

    /// Applies one edit. Returns whether the note changed.
    /// - Throws: ``ViewEditError``, or a `VaultError` when the note cannot be read or written.
    @discardableResult
    public func apply(_ edit: ViewEdit) throws -> Bool {
        let original = try vault.readNote(at: edit.notePath)
        let updated = try Self.apply(edit, to: original)
        guard updated != original else { return false }
        try write(updated, at: edit.notePath, ifUnchangedFrom: original)
        return true
    }

    /// Changes the text of one note by `change`, written the same way as an edit of a view. Returns the text the
    /// note has then.
    /// - Throws: what `change` throws, ``ViewEditError``, or a `VaultError`.
    @discardableResult
    public func rewrite(_ path: String, _ change: (String) throws -> String) throws -> String {
        let original = try vault.readNote(at: path)
        let updated = try change(original)
        if updated != original { try write(updated, at: path, ifUnchangedFrom: original) }
        return updated
    }

    /// A note that is being locked (docs/16) is refused by the vault at the write; the edit reports it as its own error.
    private func write(_ text: String, at path: String, ifUnchangedFrom original: String) throws {
        do {
            try vault.replaceNoteKeepingForm(text, at: path, ifUnchangedFrom: original)
        } catch VaultError.noteBeingLocked {
            throw ViewEditError.noteBeingLocked(path: path)
        }
    }

    /// Applies edits one after another, for example a value set on several selected rows. The edits of one note
    /// are made on one reading and written once; if one of them fails, the others still apply (its outcome says
    /// why). When writing a note fails, none of its edits is reported as done.
    public func apply(_ edits: [ViewEdit]) -> [ViewEditOutcome] {
        var order: [String] = []
        var groups: [String: [Int]] = [:]
        for (position, edit) in edits.enumerated() {
            if groups[edit.notePath] == nil { order.append(edit.notePath) }
            groups[edit.notePath, default: []].append(position)
        }
        var outcomes = [Result<Bool, any Error>?](repeating: nil, count: edits.count)
        for path in order {
            let positions = groups[path] ?? []
            let original: String
            do {
                original = try vault.readNote(at: path)
            } catch {
                for position in positions { outcomes[position] = .failure(error) }
                continue
            }
            var text = original
            for position in positions {
                do {
                    let updated = try Self.apply(edits[position], to: text)
                    outcomes[position] = .success(updated != text)
                    text = updated
                } catch {
                    outcomes[position] = .failure(error)
                }
            }
            guard text != original else { continue }
            do {
                try write(text, at: path, ifUnchangedFrom: original)
            } catch {
                for position in positions {
                    if case .success = outcomes[position] { outcomes[position] = .failure(error) }
                }
            }
        }
        return edits.indices.map { ViewEditOutcome(edit: edits[$0], result: outcomes[$0] ?? .success(false)) }
    }
}
