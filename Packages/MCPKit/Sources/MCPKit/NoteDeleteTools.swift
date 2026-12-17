import Foundation
import IndexKit
import VaultKit

// The delete tools of the Note62 MCP server (docs/08, docs/13). They never delete for good: an item goes to the trash
// of the vault (`.trash/`, `Vault.moveToTrash`), the same way as a delete in the app, so the owner restores it there
// (the trash of the app, 30 days) and the app and `note62d` have one mechanism, not two.
//
// | Tool | Does |
// | --- | --- |
// | `delete_note` | a note to the trash; its text is kept in the version history first |
// | `delete_file` | an attachment or another file that is not a note to the trash |
//
// There is no tool for a folder: a folder would have to be checked item by item (a locked note, an excluded or a
// protected folder below it), and what is below it is not in the history. An agent that wants to clear a folder
// deletes its notes and files one by one, each under the rules below.

func deleteNoteTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "delete_note", title: "Delete a note",
        description:
            "Moves a note to the trash of the vault. It is not deleted for good: the owner can restore it from the "
            + "trash of the app. Links to it in other notes are not changed; the result says how many of them now "
            + "point nowhere, so you can fix them (edit_note). Not possible for locked notes, in protected folders "
            + "and for paths that are not available to agents.",
        inputSchema: objectSchema(["path": pathProperty], required: ["path"]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "delete_note", arguments) {
            try arguments.requireOnly(["path"])
            let path = try writer.policy.notePath(try arguments.requiredString("path"))
            return try await writer.deleteNote(path)
        }
    }
}

func deleteFileTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "delete_file", title: "Delete an attachment or another file",
        description:
            "Moves a file that is not a note (an image, a PDF, a diagram ...) to the trash of the vault. It is not "
            + "deleted for good: the owner can restore it from the trash of the app. Notes that embed or link to it "
            + "are not changed; the result says which ones now point nowhere. Use delete_note for notes. Not possible "
            + "for folders, for encrypted files of locked notes, in protected folders and for paths that are not "
            + "available to agents. In a vault that has locked notes it is refused, because the links inside locked "
            + "notes are not known and the file may be used by one of them.",
        inputSchema: objectSchema(
            [
                "path": [
                    "type": "string",
                    "description": "Vault-relative path of the file, e.g. 'attachments/photo.png'.",
                ]
            ], required: ["path"]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "delete_file", arguments) {
            try arguments.requireOnly(["path"])
            let path = try writer.policy.filePath(try arguments.requiredString("path"))
            return try await writer.deleteFile(path)
        }
    }
}

/// The links that point to a deleted item and are left behind.
private struct BrokenLinks {
    /// The links; nil when the index does not count them (an attachment: only the notes are known).
    var links: Int?
    var notes: [String]
}

extension NoteWriter {
    /// What is typed in every window of the vault is saved first (an editor of another window would write a deleted or
    /// moved note back); when something cannot be saved the call is refused.
    func requireEverythingSaved() async throws {
        if let saveAll = configuration.settleVault, !(await saveAll()) {
            throw ToolError(
                "Something typed in the app cannot be saved yet (a conflict with the file). Try again later.")
        }
    }

    // MARK: Notes

    func deleteNote(_ requested: String) async throws -> WriteDone {
        try policy.allowed(requested)
        let path = try resolveExisting(requested, notFound: "Note not found: \(requested)")
        try policy.existing(path)
        await configuration.settle?([path])
        try await requireEverythingSaved()
        let notes = configuration.notes
        let current = try read(path)
        let prefix = hasBOM(path) ? "\u{FEFF}" : ""
        let broken = try await brokenLinks(toNote: path)
        let summary = Self.deleteSummary("a note", broken)
        if actor.proposalsOnly {
            return try await propose(
                tool: "delete_note", path: path, old: "", new: "", summary: summary, showsDiff: false)
        }
        // The text goes to the history first: when it cannot be kept, nothing is deleted.
        let version: String?
        do {
            version = try await configuration.history.preserve(
                path: path, data: Data((prefix + current).utf8), tool: "delete_note", protecting: [])
        } catch {
            configuration.log("history failed for delete_note: \(error)")
            throw ToolError("The version history is not available, so the note was not deleted.")
        }
        try await recheck(path, saved: version)
        try Task.checkCancellation()
        let vault = vault
        let policy = policy
        let moment = notes.clock()
        let trashed: String
        do {
            // The note goes only while it still has the text that was kept, it is not locked meanwhile and it is
            // still a plain file. A note that changed is never deleted on the strength of its new text: the caller
            // reads it again and decides.
            trashed = try await configuration.serializer.exclusively {
                try policy.allowed(path)
                try Self.requireRegularFile(path, in: vault)
                return try vault.moveToTrash(path, ifUnchangedFrom: current, at: moment)
            }
        } catch VaultError.conflict {
            throw WriteConflict(
                message:
                    "The note was changed by someone else while it was being deleted. It was not deleted: "
                    + "read the note again and decide whether it should still go.")
        } catch VaultError.notFound, VaultError.symbolicLink, VaultError.invalidPath {
            throw ToolError("Note not found: \(path)")
        } catch let error as VaultError {
            throw Self.describe(error)
        }
        return Self.deleted(path, trashed: trashed, summary: summary, broken: broken, version: version)
    }

    // MARK: Files

    func deleteFile(_ requested: String) async throws -> WriteDone {
        let encrypted = try policy.lockedTwin(requested)
        if NoteAccess.isLocked(requested) || encrypted {
            throw ToolError(
                "This file is encrypted because it belongs to a locked note. Agents cannot delete it.")
        }
        if NoteAccess.isNote(requested) { throw ToolError("This is a note: use delete_note.") }
        try policy.allowed(requested)
        let path = try resolveExisting(requested, notFound: "File not found: \(requested)")
        try policy.allowed(path)
        if NoteAccess.isNote(path) { throw ToolError("This is a note: use delete_note.") }
        try Self.requireRegularFile(path, in: vault)
        // A diagram source open in an editor is saved first: its autosave would write the deleted file back.
        await configuration.settle?([path])
        try await requireEverythingSaved()
        // The links inside locked notes are not known (docs/16, "Přílohy a Nepoužité přílohy"): a plain attachment
        // may be the one a locked note shows, and the trash would break that note without anybody seeing it.
        if try Self.vaultHoldsLockedNotes(vault) { throw Self.lockedNotesRefusal }
        let broken = try await brokenLinks(toFile: path)
        let summary = Self.deleteSummary("a file", broken)
        if actor.proposalsOnly {
            return try await propose(
                tool: "delete_file", path: path, old: "", new: "", summary: summary, showsDiff: false)
        }
        try Task.checkCancellation()
        let vault = vault
        let policy = policy
        let moment = configuration.notes.clock()
        let trashed: String
        do {
            trashed = try await configuration.serializer.exclusively {
                try policy.allowed(path)
                // Replaced by a folder or a link while the call waited: that is not what was checked.
                try Self.requireRegularFile(path, in: vault)
                // A locked note (or a protected folder) that arrived while the call waited, e.g. by sync, may use it.
                if try Self.vaultHoldsLockedNotes(vault) { throw Self.lockedNotesRefusal }
                return try vault.moveToTrash(path, at: moment)
            }
        } catch VaultError.notFound, VaultError.symbolicLink, VaultError.invalidPath {
            throw ToolError("File not found: \(path)")
        } catch let error as VaultError {
            throw Self.describe(error)
        }
        return Self.deleted(path, trashed: trashed, summary: summary, broken: broken, version: nil)
    }

    // MARK: Common

    /// The path as the file system spells it (an agent may use another letter case or Unicode form than the vault).
    /// More than one entry under the same name (a volume that tells case apart) is not guessed: the exact spelling
    /// wins, otherwise the caller is asked to use it.
    private func resolveExisting(_ path: String, notFound: String) throws -> String {
        let found = try policy.entries(like: path)
        if found.contains(path) { return path }
        guard let first = found.first else { throw ToolError(notFound) }
        guard found.count == 1 else {
            throw ToolError("Several items have this name when letter case is ignored. Use the exact name.")
        }
        return first
    }

    /// A plain file: not a folder, not a link (the vault does not follow links), nothing else.
    private static func requireRegularFile(_ path: String, in vault: Vault) throws {
        let url: URL
        do {
            url = try vault.url(for: path)
        } catch {
            throw ToolError("File not found: \(path)")
        }
        guard let type = try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
        else { throw ToolError("File not found: \(path)") }
        switch type {
        case .typeRegular: return
        case .typeDirectory:
            throw ToolError(
                "This is a folder. Agents do not delete folders: delete the notes and files in it one by one.")
        default: throw ToolError(WritePolicy.unavailable)
        }
    }

    /// True when the vault has a locked note or a protected folder (the index does not know what they link to).
    private static let lockedNotesRefusal = ToolError(
        "This vault has locked notes. Links inside them are not known to agents, so a file that one of them "
            + "may use is not deleted by agents. Ask the owner to delete it in the app.")

    private static func vaultHoldsLockedNotes(_ vault: Vault) throws -> Bool {
        if !(try ProtectedFolders(vault: vault)).folders.isEmpty { return true }
        guard
            let walk = FileManager.default.enumerator(
                at: vault.rootURL, includingPropertiesForKeys: nil, options: [.skipsPackageDescendants])
        else { throw ToolError("The vault cannot be read, so nothing is deleted now.") }
        for case let url as URL in walk {
            let name = url.lastPathComponent
            let isInternal = name == Vault.trashFolderName || name == Vault.metadataFolderName
            if walk.level == 1 && isInternal {
                walk.skipDescendants()
            } else if NoteAccess.isLocked(name) {
                return true
            }
        }
        return false
    }

    /// The notes whose links point to the note and now point nowhere. The index is brought up to date first. Notes that
    /// agents cannot see are not counted, as in `get_backlinks`.
    private func brokenLinks(toNote path: String) async throws -> BrokenLinks {
        let notes = configuration.notes
        _ = try await VaultIndexer(vault: notes.vault, index: notes.index).sync()
        guard let note = try await notes.index.note(atPath: path) else { return BrokenLinks(links: 0, notes: []) }
        let links = try await notes.index.backlinks(to: note.id).filter { access.canReveal($0.source.path) }
        var seen = Set<String>()
        let sources = links.map(\.source.path).filter { seen.insert($0).inserted }
        return BrokenLinks(links: links.count, notes: sources)
    }

    private func brokenLinks(toFile path: String) async throws -> BrokenLinks {
        let notes = configuration.notes
        _ = try await VaultIndexer(vault: notes.vault, index: notes.index).sync()
        let sources = try await notes.index.notesLinking(toAttachment: path).filter { access.canReveal($0) }.sorted()
        return BrokenLinks(links: nil, notes: sources)
    }

    /// The most paths of linking notes that the answer lists.
    private static let listedNotes = 20

    private static func deleteSummary(_ what: String, _ broken: BrokenLinks) -> String {
        var summary = "moved \(what) to the trash"
        if !broken.notes.isEmpty {
            let links = broken.links.map { "\($0) link\($0 == 1 ? "" : "s") in " } ?? "links in "
            summary += ", \(links)\(broken.notes.count) note(s) now point nowhere"
        }
        return summary
    }

    private static func deleted(
        _ path: String, trashed: String, summary: String, broken: BrokenLinks, version: String?
    ) -> WriteDone {
        var extra: [String: JSONValue] = [
            "trashed": true, "brokenLinkNotes": .int(broken.notes.count),
            "restore": "The owner can restore it from the trash of the app (kept for 30 days).",
        ]
        if let links = broken.links { extra["brokenLinks"] = .int(links) }
        if !broken.notes.isEmpty {
            extra["linkingNotes"] = .array(broken.notes.prefix(listedNotes).map { .string($0) })
            extra["warning"] = .string(
                "Links to the deleted item were left as they are and point nowhere. Notes that agents cannot see "
                    + "and locked notes are not counted.")
        }
        var done = WriteDone(outcome: .applied, path: path, summary: summary, extra: extra)
        done.version = version
        done.proposedDestination = trashed
        return done
    }
}
