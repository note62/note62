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
        let tree = try vault.scan()
        let files = tree.files.map(\.path)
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
        return LockedOverlay(
            notes: notes, files: protected, isComplete: !Self.hasUnreadable(tree),
            inventoryHash: Self.inventoryHash(of: files))
    }

    /// A fingerprint of the list of files of the vault: a file that came or went changes it.
    static func inventoryHash(of files: [String]) -> String {
        sha256Hex(Data(files.map(Keys.path).sorted().joined(separator: "\n").utf8))
    }

    /// The fingerprint of the vault as it is now (the apply compares it with the one of the plan).
    func currentInventoryHash() throws -> String { Self.inventoryHash(of: try vault.scan().files.map(\.path)) }

    /// The scan left out something it could not read (a folder without access): a note there may use any attachment.
    static func hasUnreadable(_ tree: VaultTree) -> Bool { tree.issues.contains { $0.kind == .unreadable } }

    /// Whether the whole vault could be read: only then is it known who uses an attachment. Every decision about the
    /// attachments of a moved note asks it (the scan of the plan, the same one that finds the locked notes).
    func vaultIsReadable(overlay: LockedOverlay?) -> Bool {
        if let overlay { return overlay.isComplete }
        guard let tree = try? vault.scan() else { return false }
        return !Self.hasUnreadable(tree)
    }

    /// The text of a locked note, read once in a plan (``LockedOverlay/reads``).
    func readLocked(_ path: String, overlay: LockedOverlay) throws -> (text: String, hasBOM: Bool) {
        guard let locked else { throw LinkRefactorError.notFound(path) }
        return try overlay.reads.text(of: path) {
            do { return try locked.read(path) } catch {
                throw LinkRefactorError.failed(
                    path: path, message: "The locked note cannot be read: \(Self.describe(error))", rolledBack: true)
            }
        }
    }

    /// The text of a note for the plan: a locked one is decrypted by the host, in memory.
    func readText(_ path: String, overlay: LockedOverlay?) throws -> (text: String, hasBOM: Bool) {
        if let overlay, overlay.isLockedNote(path) { return try readLocked(path, overlay: overlay) }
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

    /// The files a note links to, by their plain names.
    func linkedFiles(by text: String, of note: String, in snapshot: LinkSnapshot) -> [String] {
        var files: [String] = []
        for link in MarkdownDocument(text).links {
            guard let parsed = ParsedLink(link), !parsed.target.isEmpty,
                case .file(let path) = snapshot.resolve(parsed, from: note)
            else { continue }
            files.append(path)
        }
        return files
    }

    /// The files the diagrams of a note include with `!include` (also inside the diagrams it embeds), by their plain
    /// names. The links do not show them; the host decides, with the rules of the preview
    /// (``LockedNoteAccess/includedFiles(in:of:)``).
    func includedFiles(
        by text: String, of note: String, in snapshot: LinkSnapshot, overlay: LockedOverlay
    ) throws -> [String] {
        guard let locked, text.contains("!include") else { return [] }
        let stored = try locked.includedFiles(in: text, of: note)
        return stored.map { overlay.plain($0) }.filter { snapshot.containsFile(at: $0) }
    }

    /// Remembers the text of an included file (a text; an image or a file too large includes nothing).
    func recordInclude(_ path: String, overlay: LockedOverlay) {
        if overlay.isStoredLocked(path) {
            if let text = try? readLocked(path, overlay: overlay).text {
                overlay.inputs.record(path, text: text, locked: true)
            }
        } else if let text = try? vault.readNote(at: path, maxBytes: 256 * 1024) {
            overlay.inputs.record(path, text: text, locked: false)
        }
    }

    /// The files a note links to, by their plain names, as the host reads links: the complete list the preview and the
    /// protection of attachments use (multi-line destinations, reference definitions, HTML, wikilinks, embeds).
    /// ``linkedFiles(by:of:in:)`` knows only what the line-based model reports.
    func hostLinkedFiles(
        by text: String, of note: String, in snapshot: LinkSnapshot, overlay: LockedOverlay
    ) throws -> [String] {
        guard let locked else { return [] }
        return try locked.linkedFiles(in: text, of: note).map { overlay.plain($0) }.filter {
            snapshot.containsFile(at: $0)
        }
    }

    /// Who uses which file, for the attachments that go with a moved note (in a plan with locked notes in view).
    struct AttachmentUsage {
        /// The files (by `Keys.path`) that a diagram includes with `!include`: they never go along, because the
        /// include is relative to the note that has it and is not rewritten.
        var included: Set<String> = []
        /// The notes (by `Keys.path`) that link to each file (by `Keys.path`).
        var users: [String: Set<String>] = [:]
    }

    /// The use of every file by every note and diagram file of the vault, readable or locked: the one place that
    /// tells who uses an attachment, with the host's complete reading of links and includes. `nil` when that cannot be
    /// told: any source (note or diagram file, readable or protected) that cannot be read now, or that the host cannot
    /// decide, means nothing goes along.
    func attachmentUsage(in snapshot: LinkSnapshot, overlay: LockedOverlay) -> AttachmentUsage? {
        var usage = AttachmentUsage()
        // The decision stands on every text read below and on the list of files: the apply checks both.
        overlay.inputs.useInventory()
        let diagrams = snapshot.files.filter { DiagramFile.isDiagram(VaultPath.name(of: $0)) }
        for path in snapshot.notes.map(\.path) + diagrams {
            let text: String
            if overlay.isStoredLocked(path) {
                // A locked note or a protected diagram file: read in memory by the host.
                guard let read = try? readLocked(path, overlay: overlay).text else { return nil }
                text = read
            } else {
                // Readable or not by nature, this one counts the same: when it cannot be read now, what it uses is
                // unknown and nothing goes along (it would break when it can be read).
                guard let read = try? vault.readNote(at: path) else { return nil }
                text = read
            }
            overlay.inputs.record(path, text: text, locked: overlay.isStoredLocked(path))
            guard let included = try? includedFiles(by: text, of: path, in: snapshot, overlay: overlay) else {
                return nil
            }
            // What an include pulls in, at any depth, is read by the host: the files themselves are inputs too.
            for file in included { recordInclude(file, overlay: overlay) }
            usage.included.formUnion(included.map(Keys.path))
            guard !DiagramFile.isDiagram(VaultPath.name(of: path)) else { continue }
            guard let linked = try? hostLinkedFiles(by: text, of: path, in: snapshot, overlay: overlay) else {
                return nil
            }
            for file in linked { usage.users[Keys.path(file), default: []].insert(Keys.path(path)) }
        }
        return usage
    }
}
