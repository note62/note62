import Foundation
import VaultKit

// The version history tools of the Note62 MCP server (docs/08, #681, part 6). Every write of an agent keeps the replaced
// text in the version history of the vault (`NoteVersionRecorder`); these tools let the agent look at it and go back.
//
// | Tool | Does |
// | --- | --- |
// | `list_versions` | the saved versions of a note, newest first (id, time, size, reason) |
// | `read_version` | the text of one version |
// | `restore_version` | writes the text of a version back as the note; the current text goes to the history first |
//
// Only notes an agent may see have history here: not locked notes, not protected or hidden folders.

private let versionProperty: JSONValue = [
    "type": "string", "description": "The 'id' of a version from list_versions.",
]

/// The part of a long text that fits into one answer: at most `max_characters` characters and as many bytes as a result
/// may have, from the 1-based `start_character`. The answer says where to continue (`nextStartCharacter`), so a text
/// longer than one result can still be read whole, in parts.
struct TextWindow {
    var text: String
    var start: Int
    var next: Int?

    static func properties(_ config: NoteToolsConfiguration) -> [String: JSONValue] {
        [
            "start_character": [
                "type": "integer", "minimum": 1,
                "description":
                    "The first character of the text to return (default 1); continue at 'nextStartCharacter'.",
            ],
            "max_characters": [
                "type": "integer", "minimum": 1, "maximum": .int(config.maxNoteCharacters),
                "description": "Cut the text here (default \(config.defaultNoteCharacters)).",
            ],
        ]
    }

    init(_ full: String, _ arguments: ToolArguments, _ config: NoteToolsConfiguration) throws {
        start = try arguments.int("start_character", in: 1...Int.max) ?? 1
        let budget =
            try arguments.int("max_characters", in: 1...config.maxNoteCharacters) ?? config.defaultNoteCharacters
        let rest = full.dropFirst(start - 1)
        if start > 1 && rest.isEmpty && !full.isEmpty && start - 1 > full.count {
            throw ToolError("'start_character' is beyond the end of the text (\(full.count) characters).")
        }
        var taken = 0
        var bytes = 0
        for character in rest {
            let width = serializedBytes(String(character))
            if taken >= budget || (taken > 0 && bytes + width > config.maxResultBytes) { break }
            taken += 1
            bytes += width
        }
        text = String(rest.prefix(taken))
        next = taken < rest.count ? start + taken : nil
    }

    func add(to result: inout [String: JSONValue]) {
        result["content"] = .string(text)
        if start > 1 { result["startCharacter"] = .int(start) }
        result["truncated"] = .bool(next != nil)
        if let next { result["nextStartCharacter"] = .int(next) }
    }
}

extension NoteWriter {
    /// The text of version `id` of the note, without BOM and with normalized line ends, as a note is read.
    fileprivate func versionText(_ path: String, _ id: String) async throws -> (text: String, info: NoteVersionInfo) {
        let versions: [NoteVersionInfo]
        do {
            versions = try await configuration.history.versions(of: path)
        } catch let error as ToolError {
            throw error
        } catch {
            configuration.log("history could not be listed: \(error)")
            throw ToolError("The version history cannot be read now.")
        }
        guard let info = versions.first(where: { $0.id == id }) else {
            throw ToolError("Version not found: \(id). List the versions again.")
        }
        guard info.size <= configuration.notes.maxFileBytes else {
            throw ToolError("This version is larger than \(configuration.notes.maxFileBytes) bytes.")
        }
        let data: Data
        do {
            data = try await configuration.history.data(ofVersion: id, path: path)
        } catch let error as ToolError {
            throw error
        } catch {
            configuration.log("history version could not be read: \(error)")
            throw ToolError("This version cannot be read (its content is missing from the history).")
        }
        guard let text = NoteText.decode(data) else { throw ToolError("This version is not valid UTF-8 text.") }
        if WritePolicy.looksLocked(text) { throw ToolError(lockedMessage) }
        return (text, info)
    }
}

func listVersionsTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "list_versions", title: "List the versions of a note",
        description:
            "Lists the saved versions of a note in the version history of the vault, newest first: 'id', 'date', "
            + "'size' and 'reason' (why it was kept: 'saved' by the editor, 'replacedByAgent' before a change made "
            + "through these tools …), and 'client' when a named program made that change. Read one "
            + "with read_version, go back to it with restore_version. A long list continues with the 'nextCursor'.",
        inputSchema: objectSchema(
            [
                "path": pathProperty, "limit": Paging.limitProperty(writer.configuration.notes),
                "cursor": Paging.cursorProperty,
            ], required: ["path"]),
        readOnly: false
    ) { arguments in
        try arguments.requireOnly(["path", "limit", "cursor"])
        let path = try writer.policy.notePath(try arguments.requiredString("path"))
        try writer.policy.existing(path, writing: false)
        let paging = try Paging(arguments, configuration: writer.configuration.notes)
        let all: [NoteVersionInfo]
        do {
            all = try await writer.configuration.history.versions(of: path)
        } catch let error as ToolError {
            throw error
        } catch {
            writer.configuration.log("history could not be listed: \(error)")
            throw ToolError("The version history cannot be read now.")
        }
        let (page, next) = paging.slice(all)
        let items = page.map { version -> JSONValue in
            var item: [String: JSONValue] = [
                "id": .string(version.id), "date": .string(version.date.isoString), "size": .int(version.size),
                "reason": .string(version.reason),
            ]
            if let client = version.client { item["client"] = .string(client) }
            return .object(item)
        }
        return pageResult(items, next: next, extra: ["path": .string(path), "total": .int(all.count)])
    }
}

func readVersionTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "read_version", title: "Read a version of a note",
        description:
            "Returns the text of one saved version of a note (the 'id' from list_versions) as 'content'. It does not "
            + "change anything. A long text is cut at 'max_characters'; the result then says where to continue "
            + "('nextStartCharacter', pass it as 'start_character'). To go back to it use restore_version.",
        inputSchema: objectSchema(
            ["path": pathProperty, "version": versionProperty].merging(
                TextWindow.properties(writer.configuration.notes)
            ) { first, _ in first },
            required: ["path", "version"]),
        readOnly: false
    ) { arguments in
        try arguments.requireOnly(["path", "version", "start_character", "max_characters"])
        let path = try writer.policy.notePath(try arguments.requiredString("path"))
        try writer.policy.existing(path, writing: false)
        let (text, info) = try await writer.versionText(path, try arguments.requiredString("version"))
        var result: [String: JSONValue] = [
            "path": .string(path), "version": .string(info.id), "date": .string(info.date.isoString),
            "reason": .string(info.reason),
        ]
        try TextWindow(text, arguments, writer.configuration.notes).add(to: &result)
        return ToolOutput(.object(result))
    }
}

func restoreVersionTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "restore_version", title: "Restore a version of a note",
        description:
            "Writes a saved version of a note (the 'id' from list_versions) back as the note. It is a change like any "
            + "other: the current text is kept in the version history first, so the restore can be undone with "
            + "another restore_version. The note must exist; a deleted note comes back with restore_from_trash.",
        inputSchema: objectSchema(["path": pathProperty, "version": versionProperty], required: ["path", "version"]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "restore_version", arguments) {
            try arguments.requireOnly(["path", "version"])
            let path = try writer.policy.notePath(try arguments.requiredString("path"))
            try writer.policy.existing(path)
            let (text, info) = try await writer.versionText(path, try arguments.requiredString("version"))
            var done = try await writer.modify(tool: "restore_version", path: path) { _ in
                NoteChange(
                    text: text, summary: "restored the version of \(info.date.isoString)",
                    extra: ["restoredVersion": .string(info.id)])
            }
            if done.outcome == .unchanged { done.summary = "The note already has the text of this version." }
            return done
        }
    }
}
