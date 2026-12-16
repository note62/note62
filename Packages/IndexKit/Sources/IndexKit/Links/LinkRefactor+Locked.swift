import Foundation
import MarkdownKit
import VaultKit

// The locked notes of a plan (docs/16): which items of the vault are locked, how they are read and how a move of
// theirs is stored on the disk. See ``LockedNoteAccess``.

extension LinkRefactor {
    // MARK: Locked notes

    /// The locked notes and protected attachments of the vault by the files on the disk; `nil` without
    /// ``locked`` (the session is locked, or the caller does not look at locked notes).
    func loadOverlay() throws -> LockedOverlay? {
        guard locked != nil else { return nil }
        let files = try vault.scan().files.map(\.path)
        let all = Set(files.map(Keys.path))
        var notes: [String] = []
        var protected: [String] = []
        for path in files where LockedOverlay.hasSuffix(path) {
            let plain = String(path.dropLast(Vault.lockedSuffix.count))
            if Keys.isNote(plain) {
                notes.append(plain)
            } else if !all.contains(Keys.path(plain)) {
                // A protected attachment with a plain file of the same name: the links mean the plain file.
                protected.append(plain)
            }
        }
        return LockedOverlay(notes: notes, files: protected)
    }

    func readLocked(_ path: String) throws -> (text: String, hasBOM: Bool) {
        guard let locked else { throw LinkRefactorError.notFound(path) }
        do { return try locked.read(path) } catch {
            throw LinkRefactorError.failed(
                path: path, message: "The locked note cannot be read: \(Self.describe(error))", rolledBack: true)
        }
    }

    /// The text of a note for the plan: a locked one is decrypted by the host, in memory.
    func readText(_ path: String, overlay: LockedOverlay?) throws -> (text: String, hasBOM: Bool) {
        if overlay?.isLockedNote(path) == true { return try readLocked(path) }
        return (try vault.readNote(at: path), try vault.startsWithBOM(path))
    }

    /// The move as it is done on the disk: the files of locked items have the suffix of locked files.
    func stored(_ move: PlannedMove, overlay: LockedOverlay?) -> PlannedMove {
        guard let overlay, overlay.isStoredLocked(move.from) else { return move }
        return PlannedMove(
            from: LockedOverlay.stored(move.from), to: LockedOverlay.stored(move.to), kind: move.kind,
            reason: move.reason)
    }

    /// The notes that are in the folder on the disk. They must be those the index knows (the plan is made from the
    /// index): a note that is not indexed yet would be moved with its links unchecked. Locked notes are not in the
    /// index; they are listed from the disk as well.
    func diskNotes(of folder: String, matching indexed: [String], overlay: LockedOverlay?) throws -> [String] {
        var onDisk = try vault.scan(subtree: folder).notes.map(\.path)
        onDisk += overlay?.notes.filter { VaultPath.isDescendant($0, of: folder) } ?? []
        guard Set(onDisk.map(Keys.path)) == Set(indexed.map(Keys.path)) else {
            throw LinkRefactorError.planChanged(folder)
        }
        return onDisk
    }

    /// The files the note with this `text` uses, by their plain names: the ones it links to, and (for a note the host
    /// reads) the ones its diagrams include (`!include`, also inside the diagrams it embeds), which the links do not
    /// show. The host decides the latter, with the rules of the preview (``LockedNoteAccess/usedFiles(in:of:)``).
    func filesUsed(
        by text: String, of note: String, in snapshot: LinkSnapshot, overlay: LockedOverlay?
    ) throws -> [String] {
        var files: [String] = []
        for link in MarkdownDocument(text).links {
            guard let parsed = ParsedLink(link), !parsed.target.isEmpty,
                case .file(let path) = snapshot.resolve(parsed, from: note)
            else { continue }
            files.append(path)
        }
        if let overlay, let locked {
            for stored in try locked.usedFiles(in: text, of: note) {
                let plain = overlay.plain(stored)
                if snapshot.containsFile(at: plain) { files.append(plain) }
            }
        }
        return files
    }

    /// The files each locked note links to (by `Keys.path`), read in memory; `nil` without locked notes in view or when
    /// one of them cannot be read (it may link to anything, so no attachment is taken for used by one note alone).
    func lockedFileUsers(in snapshot: LinkSnapshot, overlay: LockedOverlay?) throws -> [String: [String]]? {
        guard let overlay else { return [:] }
        var users: [String: [String]] = [:]
        for note in overlay.notes {
            guard let text = try? readLocked(note).text,
                let files = try? filesUsed(by: text, of: note, in: snapshot, overlay: overlay)
            else { return nil }
            for path in files { users[Keys.path(path), default: []].append(Keys.path(note)) }
        }
        return users
    }
}
