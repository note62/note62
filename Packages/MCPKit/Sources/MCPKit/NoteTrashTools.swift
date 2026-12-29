import Foundation
import VaultKit

// The archive and trash tools of the Note62 MCP server (docs/08, #681, part 2). Archiving is the preferred way to get
// rid of a note: it goes into the archive folder of the vault with the links fixed, and it is one move away from
// coming back. Deleting only moves to the trash of the vault (`delete_note`, `delete_file`); nothing in these tools
// deletes a file for good except `empty_trash`, which the owner enabled on purpose and which asks for a confirmation.
//
// | Tool | Does |
// | --- | --- |
// | `archive_note` | moves a note into the archive folder of the vault (the role Archive), like the app |
// | `list_trash` | lists what the agent may see in the trash of the vault |
// | `restore_from_trash` | moves an item back to the path it had; nothing is replaced |
// | `empty_trash` | deletes for good what the agent may see in the trash (needs `confirm: true`) |
//
// What is in the trash of a locked note, of a protected folder or of a folder that is hidden from agents is not listed,
// restored or deleted by these tools.

// MARK: - archive_note

func archiveNoteTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "archive_note", title: "Archive a note",
        description:
            "Moves a note into the archive folder of the vault, the way the Archive action of the app does, and fixes "
            + "the links to it. This is the preferred way to get rid of a note you no longer need: prefer it to "
            + "delete_note. The owner can move it back. Fails when the vault has no archive folder, when the note is "
            + "in the archive already, when a note of that name is in the archive, and for locked notes and "
            + "protected folders.",
        inputSchema: objectSchema(["path": pathProperty], required: ["path"]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "archive_note", arguments) {
            try arguments.requireOnly(["path"])
            let path = try writer.policy.notePath(try arguments.requiredString("path"))
            return try await writer.archive(path)
        }
    }
}

extension NoteWriter {
    func archive(_ requested: String) async throws -> WriteDone {
        guard let folder = vault.folder(for: .archive) else {
            throw ToolError(
                "This vault has no archive folder. Ask the owner to give a folder the role Archive in the app; "
                    + "until then use move_note to a folder of your choice.")
        }
        let path = try resolveExisting(requested, notFound: "Note not found: \(requested)")
        if VaultPath.isDescendant(path, of: folder) { throw ToolError("The note is in the archive already.") }
        let target = VaultPath.join(folder, VaultPath.name(of: path))
        return try await move(from: path, to: target, updateLinks: true, tool: "archive_note")
    }
}

// MARK: - The trash

/// An item of the trash that an agent may see: a plain file whose original place is open to agents.
private struct AgentTrashItem {
    var trashPath: String
    var originalPath: String
    var size: Int64
    var trashedAt: Date
    var entry: TrashEntry
}

extension NoteWriter {
    /// What of the trash agents may see: not the encrypted files of locked notes, nothing that came from a protected
    /// folder, from a folder hidden from agents or from a place where a locked note has the name.
    fileprivate func visibleTrash() throws -> (items: [AgentTrashItem], hidden: Int) {
        var items: [AgentTrashItem] = []
        var hidden = 0
        for entry in try vault.listTrash(now: configuration.notes.clock()) {
            let original = entry.origin ?? VaultPath.components(entry.path).dropFirst().joined(separator: "/")
            let name = VaultPath.name(of: entry.path)
            guard entry.kind == .file, !NoteAccess.isLocked(name),
                (try? policy.allowed(original, writing: false)) != nil
            else {
                hidden += 1
                continue
            }
            items.append(
                AgentTrashItem(
                    trashPath: entry.path, originalPath: original, size: entry.size, trashedAt: entry.trashedAt,
                    entry: entry))
        }
        return (items, hidden)
    }

    fileprivate func listTrash(_ paging: Paging) throws -> ToolOutput {
        let (items, hidden) = try visibleTrash()
        let (page, next) = paging.slice(items)
        let shown = page.map { item -> JSONValue in
            .object([
                "path": .string(item.trashPath), "originalPath": .string(item.originalPath),
                "size": .int(Int(item.size)), "trashedAt": .string(item.trashedAt.isoString),
            ])
        }
        var extra: [String: JSONValue] = ["total": .int(items.count)]
        if hidden > 0 { extra["notShown"] = .int(hidden) }
        return pageResult(Array(shown), next: next, extra: extra)
    }

    fileprivate func restore(_ requested: String) async throws -> WriteDone {
        let parts = VaultPath.components(requested)
        guard parts.count >= 2, parts[0] == Vault.trashFolderName, !requested.contains("\\") else {
            throw ToolError("Use a path from list_trash, such as '.trash/Notes/a.md'.")
        }
        let key = parts.joined(separator: "/")
        guard let item = try visibleTrash().items.first(where: { $0.trashPath == key }) else {
            throw ToolError("Not found in the trash: \(requested)")
        }
        if actor.proposalsOnly {
            return try await propose(
                tool: "restore_from_trash", path: item.originalPath, old: "", new: "",
                summary: "restore from the trash: \(item.trashPath)", showsDiff: false)
        }
        let vault = vault
        let policy = policy
        let restored: String = try await configuration.serializer.exclusively {
            try Task.checkCancellation()
            for counter in 0..<1000 {
                let path = counter == 0 ? item.originalPath : Self.restoredName(item.originalPath, counter)
                try policy.allowed(path)
                // A name that is the same with another letter case or Unicode spelling is taken as well.
                if try !policy.entries(like: path).isEmpty { continue }
                do {
                    // One atomic rename that never replaces: a name that is taken (also a moment ago) is skipped.
                    try vault.restoreFromTrash(item.trashPath, to: path)
                    vault.removeEmptyTrashFolders()
                    return path
                } catch VaultError.alreadyExists {
                    continue
                }
            }
            throw VaultError.noFreeName(item.originalPath)
        }
        var done = WriteDone(
            outcome: .applied, path: item.trashPath, destination: restored,
            summary: restored == item.originalPath
                ? "restored from the trash" : "restored from the trash under another name: the old place was taken")
        done.extra["restoredTo"] = .string(restored)
        return done
    }

    fileprivate func emptyTrash() async throws -> WriteDone {
        if actor.proposalsOnly {
            throw ToolError("Emptying the trash cannot be proposed: only the owner does it, in the app.")
        }
        let vault = vault
        let writer = self
        // What may go is decided again here, when the write is its turn: a folder that became protected or a locked note
        // that appeared while the call waited keeps its items, and a call that was cancelled meanwhile deletes nothing.
        let (result, hidden) = try await configuration.serializer.exclusively {
            try Task.checkCancellation()
            let (items, hidden) = try writer.visibleTrash()
            return (vault.deleteFromTrash(items.map(\.entry), requireRecord: false), hidden)
        }
        if let failure = result.failure, result.deleted == 0 {
            configuration.log("empty_trash failed: \(failure)")
            throw ToolError("The trash could not be emptied.")
        }
        var done = WriteDone(
            outcome: .applied, path: Vault.trashFolderName,
            summary: "emptied the trash: \(result.deleted) item(s) deleted for good")
        done.extra = ["deleted": .int(result.deleted), "kept": .int(hidden)]
        if result.failure != nil { done.extra["warning"] = "Some items could not be deleted." }
        return done
    }

    /// `name (obnoveno).ext`, `name (obnoveno 2).ext`: the name the app gives to a file that comes back to a taken place.
    fileprivate static func restoredName(_ path: String, _ counter: Int) -> String {
        var parts = VaultPath.components(path)
        let name = parts.popLast() ?? path
        let label = counter == 1 ? " (obnoveno)" : " (obnoveno \(counter))"
        let renamed: String
        if let dot = name.unicodeScalars.lastIndex(of: "."), dot != name.unicodeScalars.startIndex {
            renamed = String(name.unicodeScalars[..<dot]) + label + String(name.unicodeScalars[dot...])
        } else {
            renamed = name + label
        }
        return (parts + [renamed]).joined(separator: "/")
    }
}

func listTrashTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "list_trash", title: "List the trash",
        description:
            "Lists files in the trash of the vault (newest first, a page at a time), with the path they had before. "
            + "Items of locked notes and protected folders are not shown. Restore one with restore_from_trash. "
            + "A long list continues with the 'nextCursor'.",
        inputSchema: objectSchema([
            "limit": Paging.limitProperty(writer.configuration.notes), "cursor": Paging.cursorProperty,
        ]),
        readOnly: false
    ) { arguments in
        try arguments.requireOnly(["limit", "cursor"])
        return try writer.listTrash(try Paging(arguments, configuration: writer.configuration.notes))
    }
}

func restoreFromTrashTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "restore_from_trash", title: "Restore from the trash",
        description:
            "Moves an item of the trash back to the path it had ('path' is the trash path from list_trash). Nothing "
            + "is replaced: when the old place is taken the item comes back under the name 'name (obnoveno).ext'. "
            + "Links to it work again by themselves. Not possible for locked notes and protected folders.",
        inputSchema: objectSchema(
            ["path": ["type": "string", "description": "Path in the trash, as list_trash gives it."]],
            required: ["path"]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "restore_from_trash", arguments) {
            try arguments.requireOnly(["path"])
            return try await writer.restore(try arguments.requiredString("path"))
        }
    }
}

func emptyTrashTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "empty_trash", title: "Empty the trash",
        description:
            "IRREVERSIBLE: deletes for good everything in the trash of the vault that list_trash shows. It cannot be "
            + "undone and the owner cannot restore it. Items of locked notes and protected folders stay. Use it only "
            + "when the owner asked for it; prefer archive_note to deleting, and leave the trash alone otherwise. "
            + "Pass confirm: true.",
        inputSchema: objectSchema(
            ["confirm": ["type": "boolean", "description": "Must be true: the trash is deleted for good."]],
            required: ["confirm"]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "empty_trash", arguments, pathKey: "confirm") {
            try arguments.requireOnly(["confirm"])
            guard try arguments.bool("confirm") == true else {
                throw ToolError(
                    "The trash was not emptied: pass confirm: true. This deletes everything in it for good.")
            }
            return try await writer.emptyTrash()
        }
    }
}
