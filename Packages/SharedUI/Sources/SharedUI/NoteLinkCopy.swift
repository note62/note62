import Foundation
import IndexKit
import MarkdownKit
import VaultKit

/// Why Copy Link gives no link (docs/09, "Copy Link").
public enum NoteLinkCopyFailure: Error, Equatable, Sendable {
    /// The file is no note that has a stable ID: not `.md`, or locked (a locked note is not indexed, so no link opens it).
    case notANote
    /// The frontmatter has the key `id` with a value that is no ID, or cannot take the key: nothing is written.
    case noUsableID
    /// The note has unsaved text the editor could not save (a conflict that is not settled, a failed write).
    case notSaved
    case failed(String)

    public var message: String {
        switch self {
        case .notANote: String(localized: "Only a note that is not locked has a link.")
        case .noUsableID:
            String(
                localized:
                    "The frontmatter of the note has no usable “id”. Fix it in the note and copy the link again.")
        case .notSaved: String(localized: "Save the note first, then copy the link again.")
        case .failed(let message): message
        }
    }
}

/// The ID a link points to (docs/09, "Copy Link"): the `id` of the note, else a random UUID that is written into that
/// one note first, through the save path of the note, keeping the rest of the file byte for byte. Nothing else is
/// written, and no other note is touched.
enum NoteLinkCopy {
    /// Whether Copy Link is offered for the file at `path`.
    static func offered(for path: String) -> Bool {
        OpenNote.takesStableID(path) && OpenNote.lockedSuffix(of: path).isEmpty
    }

    /// The ID of the closed note at `path`, after writing a random one into it when it has none. The write keeps the
    /// BOM and the line endings of the file and is refused when the file changed since it was read: then it is read
    /// and tried again.
    nonisolated static func closedNoteID(in vault: Vault, at path: String) -> Result<String, NoteLinkCopyFailure> {
        for _ in 0..<3 {
            let text: String
            do {
                text = try vault.readNote(at: path)
            } catch {
                return .failure(.failed(NoteFailureText.message(NoteFailure(error))))
            }
            switch NoteIdentity.state(in: text) {
            case .valid(let id):
                return .success(id)
            case .unreadable:
                return .failure(.noUsableID)
            case .missing:
                let id = UUID()
                let changed = StableNoteID.applying(id, to: text)
                guard changed != text else { return .failure(.noUsableID) }
                do {
                    try vault.replaceNoteKeepingForm(changed, at: path, ifUnchangedFrom: text)
                    return .success(id.uuidString.lowercased())
                } catch VaultError.conflict {
                    continue
                } catch {
                    return .failure(.failed(NoteFailureText.message(NoteFailure(error))))
                }
            }
        }
        return .failure(.notSaved)
    }
}

extension OpenNote {
    /// The ID of the open note on disk, for a link to it. Unsaved text is saved first. The editor shows an ID also when
    /// the file has none (``StableIDPreparation``); that ID is then written once, with the text the editor has, so the
    /// editor and the file stay the same and nothing is left unsaved.
    func savedStableID() -> Result<String, NoteLinkCopyFailure> {
        guard stableID != nil, Self.lockedSuffix(of: path).isEmpty else { return .failure(.notANote) }
        flushNow()
        guard !editor.isDirty, editor.conflict == nil else { return .failure(.notSaved) }
        switch NoteIdentity.state(in: editor.baseline) {
        case .valid(let id): return .success(id)
        case .unreadable: return .failure(.noUsableID)
        case .missing: break
        }
        guard case .valid = NoteIdentity.state(in: editor.text) else { return .failure(.noUsableID) }
        _ = flushOnce()
        guard !editor.isDirty, case .valid(let id) = NoteIdentity.state(in: editor.baseline) else {
            return .failure(.notSaved)
        }
        return .success(id)
    }
}

extension VaultSession {
    /// Whether Copy Link is offered for the item at `path` (docs/09): a note (`.md`) that is not locked.
    public func canCopyLink(_ path: String) -> Bool { NoteLinkCopy.offered(for: path) }

    /// The link to the note at `path` (docs/09, "Copy Link"): `note62://open?vault=…&note=…` with the `id` of the note.
    /// A note without one gets a random UUID first, written into that note only. An open note is written through its
    /// editor; a closed note with unsaved text kept from an editor is saved first.
    public func linkForCopy(_ path: String) async -> Result<NoteLink, NoteLinkCopyFailure> {
        guard NoteLinkCopy.offered(for: path) else { return .failure(.notANote) }
        let key = VaultPath.normalized(path)
        let editors = ([openNote].compactMap { $0 } + unsavedClosedNotes).filter {
            !$0.closed && VaultPath.normalized($0.path) == key
        }
        let found: Result<String, NoteLinkCopyFailure>
        if let editor = editors.first {
            found = editor.savedStableID()
        } else {
            let vault = vault
            found = await OffMain.job { NoteLinkCopy.closedNoteID(in: vault, at: path) }.value
        }
        unsavedClosedNotes.removeAll { !$0.isDirty }
        return found.flatMap { id in
            guard let link = NoteLink(vaultID: vault.id, noteID: id) else { return .failure(.noUsableID) }
            return .success(link)
        }
    }
}
