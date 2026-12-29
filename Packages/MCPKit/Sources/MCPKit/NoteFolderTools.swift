import Foundation
import IndexKit
import VaultKit

// The folder tools of part 4 of #681 (docs/08). A folder is only touched as a whole when every place in it is one an
// agent may write to: a locked note, a protected folder, an excluded folder or `.note62/` anywhere inside refuses the
// call, so a folder is never moved or deleted together with something the agent has no right to.
//
// | Tool | Does |
// | --- | --- |
// | `create_folder` | a new folder, with missing parents |
// | `delete_folder` | the whole folder to the trash; the text of its notes goes to the version history first |

private let folderProperty: JSONValue = [
    "type": "string", "description": "Vault-relative path of the folder, e.g. 'Projects/Old'.", "minLength": 1,
]

func createFolderTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "create_folder", title: "Create a folder",
        description:
            "Creates a folder, with the missing folders above it. Nothing changes when the folder exists already. "
            + "(create_note makes the folders of a new note by itself.) Not possible in protected folders and for "
            + "paths that are not available to agents.",
        inputSchema: objectSchema(["path": folderProperty], required: ["path"]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "create_folder", arguments) {
            try arguments.requireOnly(["path"])
            let path = try writer.policy.filePath(try arguments.requiredString("path"))
            return try await writer.createFolder(path)
        }
    }
}

func deleteFolderTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "delete_folder", title: "Delete a folder",
        description:
            "Moves a whole folder with everything in it to the trash of the vault. Prefer archiving (archive_note "
            + "keeps a note for search and links, and this does not). The text of "
            + "every note in the folder goes to the version history first, and the owner can restore the folder "
            + "from the trash of the app (30 days). Links to the notes are not changed; the result says how many "
            + "now point nowhere. Refused when the folder holds a locked note, a protected folder or a folder that is "
            + "not available to agents, when it holds files and the vault has locked notes (one of them may use "
            + "the files), and for a folder that is too big (then delete part of it first).",
        inputSchema: objectSchema(["path": folderProperty], required: ["path"]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "delete_folder", arguments) {
            try arguments.requireOnly(["path"])
            let path = try writer.policy.filePath(try arguments.requiredString("path"))
            return try await writer.deleteFolder(path)
        }
    }
}

/// What is in a folder: the notes and the other files (a link is a file; it is never followed).
struct FolderContents {
    var notes: [String] = []
    var files: [String] = []
    var folders: [String] = []
    var count: Int { notes.count + files.count }
}

extension NoteWriter {
    /// The most items (files, notes, folders) in a folder that a folder tool takes on.
    static let maxFolderItems = 5_000

    /// The folder as the file system spells it; it must be a plain folder (not a link, not a file).
    func existingFolder(_ requested: String) throws -> String {
        guard !VaultPath.components(requested).isEmpty else {
            throw ToolError("The root of the vault is not a folder you can use.")
        }
        try policy.allowed(requested, isDirectory: true)
        let path = try resolveExisting(requested, notFound: "Folder not found: \(requested)")
        try policy.allowed(path, isDirectory: true)
        guard let url = try? vault.url(for: path),
            let type = try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType,
            type == .typeDirectory
        else { throw ToolError("Folder not found: \(requested)") }
        return path
    }

    /// Lists what is in the folder and refuses it when something in it is not for agents: a locked note, a protected
    /// or an excluded place, an internal folder, or too many items to check.
    func inspectFolder(_ path: String) throws -> FolderContents {
        if try ProtectedFolders(vault: vault).folders.contains(where: { NoteAccess.isInFolder($0, path) }) {
            throw ToolError(WritePolicy.protectedMessage)
        }
        let fileManager = FileManager.default
        var contents = FolderContents()
        var pending = [path]
        var seen = 0
        // Folder by folder; the type of an item is its own (a link is never followed).
        while let folder = pending.popLast() {
            let names: [String]
            do {
                names = try fileManager.contentsOfDirectory(atPath: try vault.url(for: folder).path)
            } catch {
                throw ToolError("The folder cannot be read completely, so nothing was done.")
            }
            for name in names {
                seen += 1
                guard seen <= Self.maxFolderItems else {
                    throw ToolError(
                        "The folder has more than \(Self.maxFolderItems) items. Agents do not handle so big folders "
                            + "as a whole: work with its subfolders.")
                }
                let inner = VaultPath.join(folder, name)
                let type = try? fileManager.attributesOfItem(atPath: try vault.url(for: inner).path)[.type]
                let isDirectory = (type as? FileAttributeType) == .typeDirectory
                let internalName = name == Vault.metadataFolderName || name == Vault.trashFolderName
                if NoteAccess.isLocked(name) || internalName || access.isHidden(inner, isDirectory: isDirectory) {
                    throw ToolError(
                        "The folder holds something agents may not change (a locked note, an excluded or a protected "
                            + "folder). Nothing was done.")
                }
                if isDirectory {
                    pending.append(inner)
                    contents.folders.append(inner)
                } else if NoteAccess.isNote(name) && (type as? FileAttributeType) == .typeRegular {
                    contents.notes.append(inner)
                } else {
                    contents.files.append(inner)
                }
            }
        }
        contents.notes.sort()
        contents.files.sort()
        return contents
    }

    // MARK: create_folder

    func createFolder(_ path: String) async throws -> WriteDone {
        try policy.allowed(path, isDirectory: true)
        let existing = try policy.entries(like: path)
        if let found = existing.first {
            guard let url = try? vault.url(for: found),
                (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType)
                    == .typeDirectory
            else { throw ToolError("Something that is not a folder exists at this path.") }
            return WriteDone(outcome: .unchanged, path: found, summary: "The folder exists already.")
        }
        if actor.proposalsOnly {
            return try await propose(
                tool: "create_folder", path: path, old: "", new: "", summary: "created a folder", showsDiff: false)
        }
        try Task.checkCancellation()
        let vault = vault
        let policy = policy
        do {
            try await configuration.serializer.exclusively {
                try policy.allowed(path, isDirectory: true)
                try vault.createDirectory(at: path)
            }
        } catch let error as VaultError {
            throw Self.describe(error)
        }
        return WriteDone(outcome: .applied, path: path, summary: "created a folder")
    }

    // MARK: delete_folder

    func deleteFolder(_ requested: String) async throws -> WriteDone {
        let path = try existingFolder(requested)
        var contents = try inspectFolder(path)
        await configuration.settle?(contents.notes)
        try await requireEverythingSaved()
        // Something typed in an editor may have been saved just now: look again.
        contents = try inspectFolder(path)
        if !contents.files.isEmpty, try Self.vaultHoldsLockedNotes(vault) { throw Self.lockedNotesRefusal }
        let broken = try await brokenLinks(toFolder: path, contents: contents)
        let summary =
            Self.deleteSummary(
                "a folder with \(contents.notes.count) note(s) and \(contents.files.count) file(s)", broken)
        if actor.proposalsOnly {
            return try await propose(
                tool: "delete_folder", path: path, old: "", new: "", summary: summary, showsDiff: false)
        }
        // The text of every note goes to the history first: when one cannot be kept, nothing is deleted.
        var texts: [String: String] = [:]
        var versions: [String] = []
        for note in contents.notes {
            try Task.checkCancellation()
            let text = try read(note)
            let prefix = hasBOM(note) ? "\u{FEFF}" : ""
            let saved: String?
            do {
                saved = try await configuration.history.preserve(
                    path: note, data: Data((prefix + text).utf8), tool: "delete_folder", client: actor.client,
                    protecting: versions)
            } catch {
                configuration.log("history failed for delete_folder: \(error)")
                throw ToolError("The version history is not available, so the folder was not deleted.")
            }
            if let saved { versions.append(saved) }
            try await recheck(note, saved: saved)
            texts[note] = text
        }
        try Task.checkCancellation()
        let checked = contents
        let (vault, policy, kept, moment) = (vault, policy, texts, configuration.notes.clock())
        let maxBytes = configuration.notes.maxFileBytes
        let trashed: String
        do {
            // Inside the serializer no other writer changes the folder: it goes only while it holds what was kept.
            trashed = try await configuration.serializer.exclusively {
                try policy.allowed(path, isDirectory: true)
                // Something that came into the folder since it was checked has no copy in the history.
                let now = try self.inspectFolder(path)
                guard now.notes == checked.notes, now.files == checked.files else { throw VaultError.conflict(path) }
                // A locked note or a protected folder that arrived while the call waited, e.g. by sync, may use a file.
                if !now.files.isEmpty, try Self.vaultHoldsLockedNotes(vault) { throw Self.lockedNotesRefusal }
                for (note, text) in kept {
                    try policy.allowed(note)
                    guard let now = try? vault.readNote(at: note, maxBytes: maxBytes),
                        NoteText.normalized(now) == NoteText.normalized(text)
                    else { throw VaultError.conflict(note) }
                }
                return try vault.moveToTrash(path, at: moment)
            }
        } catch VaultError.conflict {
            throw WriteConflict(
                message:
                    "A note in the folder was changed while it was being deleted. The folder was not deleted: "
                    + "check it and decide whether it should still go.")
        } catch VaultError.notFound, VaultError.symbolicLink, VaultError.invalidPath {
            throw ToolError("Folder not found: \(path)")
        } catch let error as VaultError {
            throw Self.describe(error)
        }
        var done = Self.deleted(path, trashed: trashed, summary: summary, broken: broken, version: nil)
        done.extra["notes"] = .int(contents.notes.count)
        done.extra["files"] = .int(contents.files.count)
        if !versions.isEmpty {
            done.extra["versions"] = .array(versions.map { .string($0) })
            done.version = versions.joined(separator: ",")
        }
        return done
    }

    /// The notes outside the folder whose links point into it (and now point nowhere).
    private func brokenLinks(toFolder path: String, contents: FolderContents) async throws -> BrokenLinks {
        let notes = configuration.notes
        _ = try await VaultIndexer(vault: notes.vault, index: notes.index).sync()
        var sources = Set<String>()
        for note in contents.notes {
            let found = try await brokenLinks(toNote: note, syncing: false)
            sources.formUnion(found.notes.filter { !NoteAccess.isInFolder($0, path) })
        }
        for file in contents.files {
            let found = try await brokenLinks(toFile: file, syncing: false)
            sources.formUnion(found.notes.filter { !NoteAccess.isInFolder($0, path) })
        }
        return BrokenLinks(links: nil, notes: sources.sorted())
    }
}
