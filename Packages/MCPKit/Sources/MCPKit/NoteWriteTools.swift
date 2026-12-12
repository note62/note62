import Foundation
import IndexKit
import VaultKit

/// The write tools of the Note62 MCP server (docs/08, docs/13). They change the vault, so the host offers them only to
/// tokens with the `write` permission (``MCPTool/readOnly`` is false).
///
/// | Tool | Does |
/// | --- | --- |
/// | `create_note` | a new note, optionally from a template; never replaces |
/// | `append_to_note` | text at the end of a note or of a section |
/// | `edit_note` | replaces an exact piece of text (like Edit in Claude Code) |
/// | `add_task` | a new task line in a note |
/// | `update_task` | state, due date or priority of a task |
/// | `move_note` | moves or renames a note and fixes the links to it |
///
/// Every call is checked against the same rules as the read tools (excluded folders, `.note62/`, locked notes) and
/// the protected folders of docs/16, keeps the replaced content in the history, is written atomically and goes to
/// the audit log, see ``NoteWriter``. With `actor.proposalsOnly` nothing is changed: each call becomes a proposal
/// note in the inbox.
public func noteWriteTools(_ configuration: NoteWriteConfiguration, actor: WriteActor) -> [MCPTool] {
    let writer = NoteWriter(configuration, actor: actor)
    return [
        createNoteTool(writer),
        appendToNoteTool(writer),
        editNoteTool(writer),
        addTaskTool(writer),
        updateTaskTool(writer),
        moveNoteTool(writer),
    ]
}

let pathProperty: JSONValue = [
    "type": "string", "description": "Vault-relative path of the note, e.g. 'Projects/Plan.md'.",
]

/// A text argument within the size limit; text with Windows line endings is stored with `\n`.
private func textArgument(_ arguments: ToolArguments, _ key: String, _ writer: NoteWriter) throws -> String? {
    guard let text = try arguments.string(key) else { return nil }
    if text.utf8.count > writer.configuration.maxInputBytes {
        throw ToolError("'\(key)' is larger than \(writer.configuration.maxInputBytes) bytes.")
    }
    return text
}

// MARK: - create_note

private func createNoteTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "create_note", title: "Create a note",
        description:
            "Creates a new Markdown note, with missing folders. It never replaces a note: when the path exists the "
            + "call fails (use append_to_note or edit_note). 'content' is the text; 'template' is the name of a "
            + "template of the vault (its variables are filled in), 'content' is then added after it. "
            + "Not possible in protected folders.",
        inputSchema: objectSchema(
            [
                "path": [
                    "type": "string",
                    "description": "Vault-relative path of the new note, ending with '.md'.", "minLength": 4,
                ],
                "content": ["type": "string", "description": "The text of the note (Markdown, may have frontmatter)."],
                "template": ["type": "string", "description": "Name of a template note, e.g. 'Meeting'."],
            ], required: ["path"]),
        readOnly: false
    ) { arguments in
        try arguments.requireOnly(["path", "content", "template"])
        let path = try writer.policy.notePath(try arguments.requiredString("path"))
        let content = try textArgument(arguments, "content", writer)
        let template = try arguments.string("template")
        return try await writer.logged(tool: "create_note", path: path) {
            try writer.policy.allowed(path)
            var text = ""
            if let template { text = try renderTemplate(template, for: path, writer) }
            if let content {
                if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
                text += content
            }
            let normalized = NoteText.normalized(text)
            return try await writer.create(
                tool: "create_note", path: path, text: normalized,
                summary: "created a note (\(normalized.utf8.count) bytes\(template == nil ? "" : ", from a template"))")
        }
    }
}

/// The text of a template note of the vault, with its variables filled in. The template is read like any note:
/// excluded and locked templates do not exist.
private func renderTemplate(_ name: String, for path: String, _ writer: NoteWriter) throws -> String {
    let settings = VaultSettings.load(from: writer.vault)
    var file = name.hasSuffix(".md") ? name : name + ".md"
    if file.contains("/") || file.contains("\\") || file.hasPrefix(".") {
        throw ToolError("'template' is the name of a template, without a folder.")
    }
    file = VaultPath.join(settings.templatesFolder, file)
    do {
        try writer.policy.existing(file)
    } catch {
        throw ToolError("Template not found: \(name)")
    }
    let text = try writer.read(file)
    var calendar = NoteDates.calendar
    calendar.timeZone = writer.configuration.notes.timeZone
    let now = writer.configuration.notes.clock()
    let title = String(VaultPath.name(of: path).dropLast(3))
    return NoteTemplate.render(text, title: title, date: now, now: now, settings: settings, calendar: calendar).text
}

// MARK: - append_to_note

private func appendToNoteTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "append_to_note", title: "Append to a note",
        description:
            "Adds text at the end of a note, or at the end of the section under a heading (before the next heading "
            + "of the same or a higher level). The text starts on a new line; a line break is added at the end. "
            + "Use it for lists, logs and journals; use edit_note to change existing text.",
        inputSchema: objectSchema(
            [
                "path": pathProperty,
                "text": ["type": "string", "description": "The Markdown to add.", "minLength": 1],
                "heading": [
                    "type": "string",
                    "description": "Add to the end of the section under the heading with this text (e.g. 'Úkoly').",
                ],
            ], required: ["path", "text"]),
        readOnly: false
    ) { arguments in
        try arguments.requireOnly(["path", "text", "heading"])
        let path = try writer.policy.notePath(try arguments.requiredString("path"))
        guard let text = try textArgument(arguments, "text", writer), !text.isEmpty else {
            throw ToolError("Argument 'text' is required.")
        }
        let heading = try arguments.string("heading")
        return try await writer.logged(tool: "append_to_note", path: path) {
            try await writer.modify(tool: "append_to_note", path: path) { current in
                try appended(text, to: current, heading: heading)
            }
        }
    }
}

/// `text` added to `current`, at the end or in the section of `heading`.
func appended(_ text: String, to current: String, heading: String?) throws -> NoteChange {
    let crlf = current.contains("\r\n")
    let base = crlf ? current.replacingOccurrences(of: "\r\n", with: "\n") : current
    var addition = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    if !addition.hasSuffix("\n") { addition += "\n" }
    var result: String
    var summary = "appended \(addition.utf8.count) bytes"
    if let heading {
        let lines = splitLines(base)
        guard let found = section(of: lines, heading: heading) else { throw ToolError("Heading not found: \(heading)") }
        // After the last line with text of the section, so the blank lines before the next heading stay below.
        var insertAt = found.end
        while insertAt > found.start + 1, lines[insertAt - 1].allSatisfy({ $0 == " " || $0 == "\t" }) { insertAt -= 1 }
        var out = lines[..<insertAt].map(String.init)
        out += addition.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
        out += lines[insertAt...].map(String.init)
        result = out.joined(separator: "\n") + "\n"
        summary += " to a section"
    } else {
        result = base
        if !result.isEmpty && !result.hasSuffix("\n") { result += "\n" }
        result += addition
    }
    if crlf { result = result.replacingOccurrences(of: "\n", with: "\r\n") }
    return NoteChange(text: result, summary: summary)
}

// MARK: - edit_note

private func editNoteTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "edit_note", title: "Edit a note",
        description:
            "Replaces an exact piece of text in a note. 'old_text' must appear exactly once (include enough "
            + "surrounding text to make it unique) unless 'replace_all' is true; otherwise the call fails and "
            + "nothing is changed. When somebody else changed the note meanwhile and 'old_text' is gone, the call "
            + "fails and nothing is overwritten: read the note again.",
        inputSchema: objectSchema(
            [
                "path": pathProperty,
                "old_text": ["type": "string", "description": "The exact text to replace.", "minLength": 1],
                "new_text": ["type": "string", "description": "The replacement (may be empty to delete)."],
                "replace_all": ["type": "boolean", "description": "Replace every occurrence (default false)."],
            ], required: ["path", "old_text", "new_text"]),
        readOnly: false
    ) { arguments in
        try arguments.requireOnly(["path", "old_text", "new_text", "replace_all"])
        let path = try writer.policy.notePath(try arguments.requiredString("path"))
        guard let old = try textArgument(arguments, "old_text", writer), !old.isEmpty else {
            throw ToolError("'old_text' must not be empty.")
        }
        guard let new = try textArgument(arguments, "new_text", writer) else {
            throw ToolError("Argument 'new_text' is required.")
        }
        let all = try arguments.bool("replace_all") ?? false
        if old == new { throw ToolError("'old_text' and 'new_text' are the same.") }
        return try await writer.logged(tool: "edit_note", path: path) {
            try await writer.modify(tool: "edit_note", path: path) { current in
                try edited(current, replacing: old, with: new, all: all)
            }
        }
    }
}

/// `current` with `old` replaced by `new`. Compared by the exact characters (no Unicode normalization), with the
/// line endings of the note: a note with `\r\n` is matched by `old` written with `\n`.
func edited(_ current: String, replacing old: String, with new: String, all: Bool) throws -> NoteChange {
    let crlf = current.contains("\r\n")
    let base = crlf ? current.replacingOccurrences(of: "\r\n", with: "\n") : current
    let wanted = old.replacingOccurrences(of: "\r\n", with: "\n")
    let replacement = new.replacingOccurrences(of: "\r\n", with: "\n")
    var ranges: [Range<String.Index>] = []
    var from = base.startIndex
    while from < base.endIndex, let found = base.range(of: wanted, options: .literal, range: from..<base.endIndex) {
        ranges.append(found)
        from = found.upperBound
    }
    guard !ranges.isEmpty else {
        throw ToolError("'old_text' was not found in the note. Read the note again and copy the text exactly.")
    }
    if ranges.count > 1 && !all {
        throw ToolError(
            "'old_text' appears \(ranges.count) times. Add surrounding text to make it unique, or set replace_all.")
    }
    var result = base
    for range in (all ? ranges : [ranges[0]]).reversed() { result.replaceSubrange(range, with: replacement) }
    if crlf { result = result.replacingOccurrences(of: "\n", with: "\r\n") }
    let count = all ? ranges.count : 1
    return NoteChange(
        text: result,
        summary: "replaced \(count) occurrence\(count == 1 ? "" : "s") (\(old.count) -> \(new.count) characters)",
        extra: ["replacements": .int(count)])
}

// MARK: - move_note

private func moveNoteTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "move_note", title: "Move or rename a note",
        description:
            "Moves or renames a note ('to' is the new path, ending with '.md', missing folders are created). It "
            + "never replaces a note. Links in other notes that point to it are updated, and attachments only this "
            + "note uses move with it; set 'update_links' to false to move only the file. Not possible into or "
            + "out of protected folders, and not for locked notes.",
        inputSchema: objectSchema(
            [
                "from": pathProperty,
                "to": ["type": "string", "description": "The new path of the note, ending with '.md'."],
                "update_links": [
                    "type": "boolean", "description": "Fix the links to the note in other notes (default true).",
                ],
            ], required: ["from", "to"]),
        readOnly: false
    ) { arguments in
        try arguments.requireOnly(["from", "to", "update_links"])
        let from = try writer.policy.notePath(try arguments.requiredString("from"), role: "'from'")
        let to = try writer.policy.notePath(try arguments.requiredString("to"), role: "'to'")
        let links = try arguments.bool("update_links") ?? true
        return try await writer.logged(tool: "move_note", path: from, destination: to) {
            try await writer.move(from: from, to: to, updateLinks: links)
        }
    }
}

extension NoteWriter {
    func move(from: String, to: String, updateLinks: Bool) async throws -> WriteDone {
        try policy.existing(from)
        try policy.allowed(to)
        if from == to { throw ToolError("'from' and 'to' are the same.") }
        let targetExists = try exists(to)
        // A change of letter case only is a rename of the same file on a case-insensitive volume.
        if targetExists && NoteAccess.key(from) != NoteAccess.key(to) {
            throw ToolError("Something already exists at the new path.")
        }
        let notes = configuration.notes
        // Links to the note are found through the index: bring it up to date, the plan is made from it.
        _ = try await VaultIndexer(vault: notes.vault, index: notes.index).sync()
        let refactor = LinkRefactor(vault: notes.vault, index: notes.index)
        var plan: LinkChangePlan
        do {
            plan = try await refactor.planMove(from: from, to: to)
        } catch let error as LinkRefactorError {
            throw Self.describe(error)
        }
        // Everything the plan touches must be a place an agent may write to.
        for move in plan.moves {
            try policy.allowed(move.from)
            try policy.allowed(move.to)
        }
        var skipped = false
        plan.edits = plan.edits.filter { edit in
            let allowed = (try? policy.allowed(edit.path)) != nil
            if !allowed { skipped = true }
            return allowed
        }
        if !updateLinks { plan.edits = [] }
        let links = plan.rewrittenLinkCount
        let moved = plan.moves.count - 1
        var summary = "moved a note"
        if links > 0 {
            summary += ", updated \(links) link\(links == 1 ? "" : "s") in \(plan.changedNoteCount) note(s)"
        }
        if moved > 0 { summary += ", moved \(moved) attachment(s) with it" }
        var extra: [String: JSONValue] = [
            "updatedLinks": .int(links), "updatedNotes": .int(plan.changedNoteCount), "movedAttachments": .int(moved),
        ]
        if skipped {
            extra["warning"] =
                "Some links to the note were not updated: the notes that hold them are not available to agents."
        }
        if actor.proposalsOnly {
            return try await propose(
                tool: "move_note", path: from, destination: to, old: "", new: "", summary: summary, showsDiff: false)
        }
        // The notes that are rewritten go to the history first (their old text), then everything happens in one step.
        var versions: [String] = []
        for edit in plan.edits {
            do {
                let data = Data(edit.originalText.utf8)
                let saved = try await configuration.history.preserve(path: edit.path, data: data, tool: "move_note")
                if let version = saved { versions.append(version) }
            } catch {
                configuration.log("history failed for move_note: \(error)")
                throw ToolError("The version history is not available, so nothing was moved.")
            }
        }
        try Task.checkCancellation()
        let planned = plan
        do {
            _ = try await configuration.serializer.exclusively { try refactor.apply(planned) }
        } catch let error as LinkRefactorError {
            throw Self.describe(error)
        } catch let error as VaultError {
            throw Self.describe(error)
        }
        var done = WriteDone(outcome: .applied, path: from, destination: to, summary: summary, extra: extra)
        done.version = versions.first
        return done
    }

    static func describe(_ error: LinkRefactorError) -> Error {
        switch error {
        case .notFound: return ToolError("Note not found.")
        case .destinationExists: return ToolError("Something already exists at the new path.")
        case .invalidDestination: return ToolError("This is not a valid new path for the note.")
        case .movedIntoItself: return ToolError("A note cannot be moved into itself.")
        case .planChanged:
            return WriteConflict(message: "A note changed while the move was prepared. Nothing was moved; try again.")
        case .rewriteFailed, .failed: return ToolError("The note could not be moved. Nothing was changed.")
        }
    }
}
