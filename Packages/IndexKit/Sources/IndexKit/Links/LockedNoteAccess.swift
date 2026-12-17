import Foundation
import VaultKit

/// What ``LinkRefactor`` needs to move locked notes (docs/16) with their links fixed, in an unlocked session.
///
/// The index knows nothing of the text of a locked note (`Note.md.n62lock` is one of its attachments), so the host
/// reads the notes itself: they are decrypted in memory only, and what is written back is encrypted again. Nothing
/// readable reaches the disk or the index. The paths here are the plain names (`Folder/Note.md`, `attachments/pic.png`)
/// the links resolve; the file of a locked item has ``Vault/lockedSuffix`` added. Which items of the vault are locked
/// ``LinkRefactor`` finds by itself, from the files on the disk.
public protocol LockedNoteAccess: Sendable {
    /// The text of the locked note, decrypted in memory (BOM dropped), and whether the plain text started with a BOM.
    func read(_ path: String) throws -> (text: String, hasBOM: Bool)
    /// The files (as stored: a protected one has the suffix) that a note with this text links to: every kind of link
    /// the preview and the protection of attachments know (inline and reference links, also over several lines,
    /// wikilinks, embeds, HTML), resolved as the preview does. The one complete reading of links.
    func linkedFiles(in text: String, of note: String) throws -> [String]
    /// The files (as stored: a protected one has the suffix) that a note, or a diagram file, with this text includes
    /// with `!include`: in its PlantUML diagrams and in the diagrams it embeds (the rules of the preview). Locked
    /// notes are read in memory, so only the host can tell. Not the files the links point to.
    func includedFiles(in text: String, of note: String) throws -> [String]
    /// Replaces the text of the locked note with `text` (with the BOM when `bom`), encrypted, while the note is still
    /// `expected` (as ``read(_:)`` gives it, compared after ``NoteText/normalized(_:)`` on both sides).
    /// - Throws: ``VaultError/conflict(_:)`` when the note differs from `expected`.
    func replace(_ path: String, with text: String, bom: Bool, ifUnchangedFrom expected: String) throws
}

/// The locked items of a vault as ``LinkRefactor`` sees them in one plan: their plain names, and which of them are
/// stored under a name with the suffix of a locked file.
struct LockedOverlay: Sendable {
    let notes: [String]
    let files: [String]
    /// The scan that found them could read the whole vault.
    let isComplete: Bool
    /// Every locked note is read once in a plan: the text that the plan goes through and the hash it checks at the
    /// apply are of the same read, and so is what other decisions of the plan take from the note.
    let reads = Reads()
    /// What the decisions of the plan stand on: the texts it read for the use of attachments and the list of files of
    /// the vault. ``LinkChangePlan/dependencies``: the apply refuses the plan when one of them changed.
    let inputs = Inputs()
    /// The files of the vault as the scan that made this found them (a fingerprint, see ``LinkChangePlan/inventoryHash``).
    let inventoryHash: String

    final class Inputs: @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [String: PlanDependency] = [:]
        private var inventoryUsed = false

        /// The text of a note or a file was read for a decision of the plan.
        func record(_ path: String, text: String, locked: Bool) {
            let dependency = PlanDependency(path: path, hash: noteContentHash(text), locked: locked)
            lock.withLock { recorded[Keys.path(path)] = dependency }
        }

        /// The plan decided on the list of files of the vault (a new file could change the decision).
        func useInventory() { lock.withLock { inventoryUsed = true } }

        var dependencies: [PlanDependency] {
            lock.withLock { recorded.values.sorted { Keys.path($0.path) < Keys.path($1.path) } }
        }

        var usesInventory: Bool { lock.withLock { inventoryUsed } }
    }

    final class Reads: @unchecked Sendable {
        private let lock = NSLock()
        private var texts: [String: (text: String, hasBOM: Bool)] = [:]

        func text(of path: String, read: () throws -> (text: String, hasBOM: Bool)) throws -> (
            text: String, hasBOM: Bool
        ) {
            if let known = lock.withLock({ texts[Keys.path(path)] }) { return known }
            let fresh = try read()
            lock.withLock { texts[Keys.path(path)] = fresh }
            return fresh
        }
    }
    private let noteKeys: Set<String>
    private let fileKeys: Set<String>

    init(notes: [String], files: [String], isComplete: Bool = true, inventoryHash: String = "") {
        self.notes = notes
        self.files = files
        self.isComplete = isComplete
        self.inventoryHash = inventoryHash
        noteKeys = Set(notes.map(Keys.path))
        fileKeys = Set(files.map(Keys.path))
    }

    static func hasSuffix(_ path: String) -> Bool { path.lowercased().hasSuffix(Vault.lockedSuffix) }

    /// The plain name of a path that may be the stored name of a locked item.
    func plain(_ path: String) -> String {
        guard Self.hasSuffix(path) else { return path }
        let stripped = String(path.dropLast(Vault.lockedSuffix.count))
        return isStoredLocked(stripped) ? stripped : path
    }

    func isLockedNote(_ plainPath: String) -> Bool { noteKeys.contains(Keys.path(plainPath)) }

    /// The item at the plain name is stored with the suffix.
    func isStoredLocked(_ plainPath: String) -> Bool {
        let key = Keys.path(plainPath)
        return noteKeys.contains(key) || fileKeys.contains(key)
    }

    /// The name the file of a locked item has.
    static func stored(_ plainPath: String) -> String { plainPath + Vault.lockedSuffix }
}
