import Foundation
import IndexKit
import VaultKit

// The move and attachment tools of part 5 of #681 (docs/08). They use the plan of `LinkRefactor` like `move_note`, so
// the links are fixed the same way, the rewritten notes go to the history first and the audit log has one line.
//
// | Tool | Does |
// | --- | --- |
// | `move_folder` | moves or renames a folder with everything in it and fixes the links |
// | `move_file` | moves or renames a file that is not a note (an attachment) and fixes the links |
// | `write_attachment` | stores a file sent as base64 in the `attachments` folder next to a note |

func moveFolderTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "move_folder", title: "Move or rename a folder",
        description:
            "Moves or renames a whole folder ('to' is the new path of the folder itself, missing folders above it "
            + "are created). It never replaces anything. Links to its notes and files that depend on the path are "
            + "updated in other notes; set 'update_links' to false to move only the folder. Refused when the folder "
            + "holds a locked note, a protected folder or a folder that is not available to agents, when it holds "
            + "files and the vault has locked notes (one of them may use the files), for a folder that is too big, "
            + "and into or out of protected folders.",
        inputSchema: objectSchema(
            [
                "from": [
                    "type": "string", "description": "Vault-relative path of the folder, e.g. 'Projects/Old'.",
                    "minLength": 1,
                ],
                "to": [
                    "type": "string", "description": "The new path of the folder, e.g. 'Archive/Old'.",
                    "minLength": 1,
                ],
                "update_links": [
                    "type": "boolean",
                    "description": "Fix the links to the folder's notes in other notes (default true).",
                ],
            ], required: ["from", "to"]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "move_folder", arguments, pathKey: "from", destinationKey: "to") {
            try arguments.requireOnly(["from", "to", "update_links"])
            let from = try writer.policy.filePath(try arguments.requiredString("from"), role: "'from'")
            let to = try writer.policy.filePath(try arguments.requiredString("to"), role: "'to'")
            let links = try arguments.bool("update_links") ?? true
            return try await writer.moveFolder(from: from, to: to, updateLinks: links)
        }
    }
}

func moveFileTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "move_file", title: "Move or rename an attachment",
        description:
            "Moves or renames a file that is not a note (an image, a PDF, a diagram ...); 'to' is the new path of the "
            + "file, missing folders are created. It never replaces anything. Links to it in notes are updated; set "
            + "'update_links' to false to move only the file. Use move_note for notes and move_folder for folders. "
            + "Not possible for encrypted files of locked notes, in protected folders and for paths that are not "
            + "available to agents. In a vault that has locked notes it is refused, because the links inside locked "
            + "notes are not known and the file may be used by one of them.",
        inputSchema: objectSchema(
            [
                "from": [
                    "type": "string", "description": "Vault-relative path of the file, e.g. 'attachments/photo.png'.",
                    "minLength": 1,
                ],
                "to": ["type": "string", "description": "The new path of the file.", "minLength": 1],
                "update_links": [
                    "type": "boolean", "description": "Fix the links to the file in notes (default true).",
                ],
            ], required: ["from", "to"]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "move_file", arguments, pathKey: "from", destinationKey: "to") {
            try arguments.requireOnly(["from", "to", "update_links"])
            let from = try writer.policy.filePath(try arguments.requiredString("from"), role: "'from'")
            let to = try writer.policy.filePath(try arguments.requiredString("to"), role: "'to'")
            let links = try arguments.bool("update_links") ?? true
            return try await writer.moveFile(from: from, to: to, updateLinks: links)
        }
    }
}

func writeAttachmentTool(_ writer: NoteWriter) -> MCPTool {
    let limit = writer.configuration.maxAttachmentBytes
    return MCPTool(
        name: "write_attachment", title: "Save an attachment",
        description:
            "Saves a file (an image, a PDF ...) sent as base64 into the 'attachments' folder next to 'note' (or the "
            + "'attachments' folder in the root of the vault without 'note'). The file is named "
            + "'<name>-YYYY-MM-DD-HHMM.<extension>' and the name is unique in the vault; it never replaces a file. "
            + "The result has the final path and a link to put into a note (edit_note, append_to_note). At most "
            + "\(limit) bytes of the file; not for notes (use create_note), not in protected folders.",
        inputSchema: objectSchema(
            [
                "name": [
                    "type": "string", "description": "File name with its extension, e.g. 'diagram.png'.",
                    "minLength": 3,
                ],
                "data_base64": ["type": "string", "description": "The content of the file, base64.", "minLength": 1],
                "note": [
                    "type": "string",
                    "description": "Path of the note the file belongs to, e.g. 'Projects/Plan.md'.",
                ],
            ], required: ["name", "data_base64"]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "write_attachment", arguments, pathKey: "note") {
            try arguments.requireOnly(["name", "data_base64", "note"])
            let name = try arguments.requiredString("name")
            let note = try arguments.string("note").map { try writer.policy.notePath($0, role: "'note'") }
            // The encoded text is checked before it is decoded: it is a third bigger than the file.
            let encoded = try arguments.requiredString("data_base64")
            guard encoded.utf8.count <= limit / 3 * 4 + 8 else {
                throw ToolError("The file is larger than \(limit) bytes. Nothing was saved.")
            }
            guard let data = Data(base64Encoded: encoded), !data.isEmpty else {
                throw ToolError("'data_base64' is not valid base64 or is empty.")
            }
            guard data.count <= limit else { throw ToolError("The file is larger than \(limit) bytes.") }
            return try await writer.writeAttachment(name: name, data: data, note: note)
        }
    }
}

extension NoteWriter {
    // MARK: move_folder

    func moveFolder(from requested: String, to: String, updateLinks: Bool) async throws -> WriteDone {
        let from = try existingFolder(requested)
        try policy.allowed(to, isDirectory: true)
        if NoteAccess.key(from) != NoteAccess.key(to), NoteAccess.isInFolder(to, from) {
            throw ToolError("A folder cannot be moved into itself.")
        }
        var contents = try inspectFolder(from)
        await configuration.settle?(contents.notes + contents.files)
        try await requireEverythingSaved()
        // Something typed in an editor may have been saved just now: look again.
        contents = try inspectFolder(from)
        if !contents.files.isEmpty, try Self.vaultHoldsLockedNotes(vault) { throw Self.lockedNotesRefusal }
        try checkDestination(of: contents, from: from, to: to)
        let checked = contents
        let vault = vault
        let done = try await moveChecked(
            from: from, to: to, updateLinks: updateLinks, tool: "move_folder",
            what: "a folder with \(contents.notes.count) note(s) and \(contents.files.count) file(s)",
            isDirectory: true
        ) {
            // What came into the folder since it was checked (or a locked note somewhere) is not moved blindly.
            let now = try self.inspectFolder(from)
            guard now.notes == checked.notes, now.files == checked.files else { throw VaultError.conflict(from) }
            try self.checkDestination(of: now, from: from, to: to)
            if !now.files.isEmpty, try Self.vaultHoldsLockedNotes(vault) { throw Self.lockedNotesRefusal }
        }
        var result = done
        result.extra["notes"] = .int(contents.notes.count)
        result.extra["files"] = .int(contents.files.count)
        return result
    }

    /// Everything in the folder must be a place an agent may write to under its new path as well: a pattern that
    /// ignores `Private/` hides `New/Private` too, and a locked note of the same name may wait there.
    private func checkDestination(of contents: FolderContents, from: String, to: String) throws {
        func moved(_ path: String) -> String { VaultPath.join(to, String(path.dropFirst(from.count + 1))) }
        for folder in contents.folders { try policy.allowed(moved(folder), isDirectory: true) }
        for path in contents.notes + contents.files { try policy.allowed(moved(path)) }
    }

    // MARK: move_file

    func moveFile(from requested: String, to: String, updateLinks: Bool) async throws -> WriteDone {
        let encrypted = try policy.lockedTwin(requested)
        if NoteAccess.isLocked(requested) || NoteAccess.isLocked(to) || encrypted {
            throw ToolError("This file is encrypted because it belongs to a locked note. Agents cannot move it.")
        }
        if NoteAccess.isNote(requested) { throw ToolError("This is a note: use move_note.") }
        if NoteAccess.isNote(to) { throw ToolError("A file cannot become a note: 'to' must not end with '.md'.") }
        try policy.allowed(requested)
        let from = try resolveExisting(requested, notFound: "File not found: \(requested)")
        try policy.allowed(from)
        if NoteAccess.isNote(from) { throw ToolError("This is a note: use move_note.") }
        try policy.allowed(to)
        try Self.requireRegularFile(from, in: vault)
        // The links inside locked notes are not known: they may use the file under its old path.
        if try Self.vaultHoldsLockedNotes(vault) { throw Self.lockedNotesRefusal }
        let (vault, policy) = (vault, policy)
        return try await moveChecked(from: from, to: to, updateLinks: updateLinks, tool: "move_file", what: "a file") {
            // Replaced by a folder or a link while the call waited: that is not what was checked.
            try Self.requireRegularFile(from, in: vault)
            try policy.allowed(from)
            if try Self.vaultHoldsLockedNotes(vault) { throw Self.lockedNotesRefusal }
        }
    }

    // MARK: write_attachment

    func writeAttachment(name: String, data: Data, note: String?) async throws -> WriteDone {
        let parts = AttachmentName.split(name)
        guard let parts else {
            throw ToolError("'name' must be a file name with an extension, e.g. 'diagram.png'.")
        }
        guard !["md", "markdown", "n62lock"].contains(parts.fileExtension) else {
            throw ToolError("A note is not an attachment: use create_note.")
        }
        var folder = "attachments"
        if let note {
            try policy.existing(note)
            _ = try resolveExisting(note, notFound: "Note not found: \(note)")
            folder = VaultPath.join(VaultPath.parent(of: note), "attachments")
        }
        try policy.allowed(VaultPath.join(folder, "x.\(parts.fileExtension)"))
        let moment = configuration.notes.clock()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = configuration.notes.timeZone
        let stamp = AttachmentName.stamp(moment, calendar: calendar)
        let summary = "saved an attachment (\(data.count) bytes)"
        // A proposal is a note and cannot carry the bytes of a file: it would only be a name that does nothing.
        if actor.proposalsOnly {
            throw ToolError(
                "This token only proposes changes, and a file cannot be proposed. Nothing was saved: "
                    + "ask the owner to save the file or to give the token the write permission.")
        }
        try Task.checkCancellation()
        let (vault, policy, target) = (vault, policy, folder)
        let stored: String
        do {
            stored = try await configuration.serializer.exclusively {
                // The note may have been locked, or its folder protected, while the call waited.
                if let note { try policy.existing(note) }
                try policy.allowed(VaultPath.join(target, "x.\(parts.fileExtension)"))
                let taken = AttachmentName.takenNames(in: vault)
                let name = AttachmentName.firstFree(
                    stem: "\(parts.base)-\(stamp)", fileExtension: parts.fileExtension, taken: taken)
                let path = VaultPath.join(target, name)
                try policy.allowed(path)
                try vault.createFile(data, at: path)
                return path
            }
        } catch let error as VaultError {
            throw Self.describe(error)
        }
        var done = WriteDone(outcome: .applied, path: stored, summary: summary, bytes: data.count)
        done.extra["link"] = .string("![[\(VaultPath.name(of: stored))]]")
        return done
    }
}

/// The names of new attachments, as the app gives them (docs/05): `<base>-YYYY-MM-DD-HHMM.<extension>`.
enum AttachmentName {
    private static let forbidden = CharacterSet(charactersIn: "[]#^|\\/:*?\"<>").union(.controlCharacters)

    /// The base (cleaned) and the extension (lower case letters and digits) of a file name; nil without an extension.
    static func split(_ name: String) -> (base: String, fileExtension: String)? {
        let last = name.split(separator: "/").last.map(String.init) ?? name
        guard let dot = last.lastIndex(of: "."), dot != last.startIndex else { return nil }
        let fileExtension = String(
            String.UnicodeScalarView(
                last[last.index(after: dot)...].lowercased().unicodeScalars.filter {
                    CharacterSet.alphanumerics.contains($0)
                }))
        guard !fileExtension.isEmpty, fileExtension.utf8.count <= 16 else { return nil }
        var base = String(String.UnicodeScalarView(last[..<dot].unicodeScalars.filter { !forbidden.contains($0) }))
        base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasPrefix(".") { base.removeFirst() }
        base = NoteWriter.truncated(base.trimmingCharacters(in: .whitespacesAndNewlines), bytes: 120)
        return (base.isEmpty ? "Attachment" : base, fileExtension)
    }

    static func stamp(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        func two(_ value: Int?) -> String { String(format: "%02d", value ?? 0) }
        return String(format: "%04d", parts.year ?? 0) + "-" + two(parts.month) + "-" + two(parts.day) + "-"
            + two(parts.hour) + two(parts.minute)
    }

    /// The first free `stem.ext`, then `stem-2.ext`, `stem-3.ext`, ...
    static func firstFree(stem: String, fileExtension: String, taken: Set<String>) -> String {
        var counter = 1
        while true {
            let candidate = (counter == 1 ? stem : "\(stem)-\(counter)") + "." + fileExtension
            if !taken.contains(VaultPath.folded(candidate)) { return candidate }
            counter += 1
        }
    }

    /// The folded names of all files in the vault (an encrypted file is known by the name of the plain one too).
    static func takenNames(in vault: Vault) -> Set<String> {
        var names = Set<String>()
        guard
            let walk = FileManager.default.enumerator(
                at: vault.rootURL, includingPropertiesForKeys: nil, options: [.skipsPackageDescendants])
        else { return names }
        for case let url as URL in walk {
            let name = url.lastPathComponent
            if walk.level == 1, name == Vault.trashFolderName || name == Vault.metadataFolderName {
                walk.skipDescendants()
                continue
            }
            let plain = name.hasSuffix(Vault.lockedSuffix) ? String(name.dropLast(Vault.lockedSuffix.count)) : name
            names.insert(VaultPath.folded(plain))
        }
        return names
    }
}
