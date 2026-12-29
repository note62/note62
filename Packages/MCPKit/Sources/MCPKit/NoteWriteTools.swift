import Foundation
import IndexKit
import MarkdownKit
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
/// | `delete_note` | moves a note to the trash of the vault (never deletes for good) |
/// | `delete_file` | moves an attachment or another file that is not a note to the trash |
/// | `write_note` | replaces a whole note, only if its version is the one the agent read (`NoteStructureTools.swift`) |
/// | `insert_into_note` | inserts text at the start, below a heading, at the end of a section or at a line |
/// | `set_properties` | sets or removes frontmatter properties and keeps the rest of the file as it is |
/// | `add_tag` / `remove_tag` / `rename_tag` | a tag of a note, or of the whole vault (`NoteTagTools.swift`) |
/// | `capture` / `add_journal_entry` | the quick note, a new entry of a journal (`ProgramTools.swift`) |
/// | `create_folder` / `delete_folder` | a new folder, or a whole folder to the trash (`NoteFolderTools.swift`) |
/// | `move_folder` / `move_file` | moves or renames a folder or an attachment and fixes the links (`NoteMoveTools.swift`) |
/// | `write_attachment` | saves a file sent as base64 into the `attachments` folder next to a note |
///
/// Every call is checked against the same rules as the read tools (excluded folders, `.note62/`, locked notes) and
/// the protected folders of docs/16, keeps the replaced or deleted content in the history, is written atomically and goes to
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
        deleteNoteTool(writer),
        deleteFileTool(writer),
        archiveNoteTool(writer),
        listTrashTool(writer),
        restoreFromTrashTool(writer),
        emptyTrashTool(writer),
        writeNoteTool(writer),
        insertIntoNoteTool(writer),
        setPropertiesTool(writer),
        addTagTool(writer), removeTagTool(writer), renameTagTool(writer),
        createFolderTool(writer), deleteFolderTool(writer), moveFolderTool(writer), moveFileTool(writer),
        writeAttachmentTool(writer),
        listVersionsTool(writer),
        readVersionTool(writer),
        restoreVersionTool(writer),
        getDailyNoteTool(writer), completeTaskTool(writer),
        captureTool(writer), addJournalEntryTool(writer),
    ].map { $0.forPrograms(writer) }
}

let pathProperty: JSONValue = [
    "type": "string", "description": "Vault-relative path of the note, e.g. 'Projects/Plan.md'.",
]

/// A text argument within the size limit; text with Windows line endings is stored with `\n`.
func textArgument(
    _ arguments: ToolArguments, _ key: String, _ writer: NoteWriter, limit: Int? = nil
) throws -> String? {
    guard let text = try arguments.string(key) else { return nil }
    let limit = limit ?? writer.configuration.maxInputBytes
    if text.utf8.count > limit { throw ToolError("'\(key)' is larger than \(limit) bytes.") }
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
            + "With 'title' instead of 'path' the note goes to the inbox, with a number when the name is taken. "
            + "Not possible in protected folders.",
        inputSchema: objectSchema(
            [
                "path": [
                    "type": "string",
                    "description": "Vault-relative path of the new note, ending with '.md'.", "minLength": 4,
                ],
                "title": ["type": "string", "description": "The name of a note for the inbox, without '.md'."],
                "content": ["type": "string", "description": "The text of the note (Markdown, may have frontmatter)."],
                "template": ["type": "string", "description": "Name of a template note, e.g. 'Meeting'."],
            ]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "create_note", arguments) {
            try arguments.requireOnly(["path", "title", "content", "template"])
            let path = try writer.newNotePath(arguments)
            let content = try textArgument(arguments, "content", writer)
            let template = try arguments.string("template")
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
    file = VaultPath.join(TemplatesFolder(settings.templatesFolder, in: writer.vault).path, file)
    do {
        try writer.policy.existing(file, writing: false)
    } catch {
        throw ToolError("Template not found: \(name)")
    }
    let text = try writer.read(file)
    var calendar = NoteDates.calendar
    calendar.timeZone = writer.configuration.notes.timeZone
    let now = writer.configuration.notes.clock()
    let title = String(VaultPath.name(of: path).dropLast(3))
    let rendered = NoteTemplate.render(text, title: title, date: now, now: now, settings: settings, calendar: calendar)
    // The note never takes the stable ID of its template (docs/02, "New notes"); one in 'content' is kept.
    return NoteIdentity.visibleText(rendered.text)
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
        try await writer.call(tool: "append_to_note", arguments) {
            try arguments.requireOnly(["path", "text", "heading"])
            let path = try writer.policy.notePath(try arguments.requiredString("path"))
            guard let text = try textArgument(arguments, "text", writer), !text.isEmpty else {
                throw ToolError("Argument 'text' is required.")
            }
            let heading = try arguments.string("heading")
            return try await writer.modify(tool: "append_to_note", path: path) { current in
                try appended(text, to: current, heading: heading)
            }
        }
    }
}

/// The lines of a text with their line endings (`\n`, `\r\n` or a lone `\r`; the last line may have none).
func linesWithEndings(_ text: String) -> [(text: Substring, ending: Substring)] {
    var result: [(text: Substring, ending: Substring)] = []
    let scalars = text.unicodeScalars
    var start = scalars.startIndex
    var index = start
    while index < scalars.endIndex {
        if scalars[index] == "\n" || scalars[index] == "\r" {
            // `\r\n` is one ending; a lone `\r` (old Mac files) is one too.
            var next = scalars.index(after: index)
            if scalars[index] == "\r", next < scalars.endIndex, scalars[next] == "\n" {
                next = scalars.index(after: next)
            }
            result.append((Substring(scalars[start..<index]), Substring(scalars[index..<next])))
            start = next
            index = next
        } else {
            index = scalars.index(after: index)
        }
    }
    if start < scalars.endIndex { result.append((Substring(scalars[start...]), "")) }
    return result
}

func withEnding(_ text: String, _ ending: String) -> String {
    let flat = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    return ending == "\n" ? flat : flat.replacingOccurrences(of: "\n", with: ending)
}

/// `text` added to `current`, at the end or in the section of `heading`. The note keeps its own line endings
/// (a mixed note stays mixed); the new lines use the one it mostly has.
func appended(_ text: String, to current: String, heading: String?) throws -> NoteChange {
    let ending = NoteText.dominantLineEnding(of: current)
    var addition = withEnding(text, ending)
    if !addition.hasSuffix(ending) { addition += ending }
    var summary = "appended \(addition.utf8.count) bytes"
    var result: String
    if let heading {
        let lines = linesWithEndings(current)
        guard let found = section(of: lines.map(\.text), heading: heading) else {
            throw ToolError("Heading not found: \(heading)")
        }
        // After the last line with text of the section, so the blank lines before the next heading stay below.
        var insertAt = found.end
        while insertAt > found.bodyStart, lines[insertAt - 1].text.allSatisfy({ $0 == " " || $0 == "\t" }) {
            insertAt -= 1
        }
        result = spliced(addition, atLine: insertAt, into: lines, ending: ending)
        summary += " to a section"
    } else {
        result = current
        if let last = result.utf8.last, last != 10, last != 13 { result += ending }
        result += addEnsuringBlankLine(addition, after: result)
    }
    return NoteChange(text: result, summary: summary)
}

/// `lines` with `addition` put before the line `insertAt` (after the last one when it is `lines.count`).
func spliced(
    _ text: String, atLine insertAt: Int, into lines: [(text: Substring, ending: Substring)], ending: String
) -> String {
    var addition = text
    var result = ""
    for (offset, line) in lines.enumerated() {
        if offset == insertAt {
            // The addition ends with a lone CR and an empty line with LF follows: the two would read as one CRLF.
            if addition.hasSuffix("\r"), line.text.isEmpty, line.ending.hasPrefix("\n") {
                addition = String(addition.dropLast()) + "\n"
            }
            result += addEnsuringBlankLine(addition, after: result)
        }
        result += line.text
        result += line.ending.isEmpty && offset < insertAt ? Substring(ending) : line.ending
    }
    if insertAt >= lines.count { result += addEnsuringBlankLine(addition, after: result) }
    return result
}

/// `addition` as it is joined to `before`. A text that ends with a lone CR and an addition that starts with an empty
/// line (`\n`) would read as one CRLF and the blank line would vanish: that first line ends with CR as well.
private func addEnsuringBlankLine(_ addition: String, after before: String) -> String {
    guard before.utf8.last == 13, addition.utf8.first == 10 else { return addition }
    return "\r" + addition.dropFirst()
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
        try await writer.call(tool: "edit_note", arguments) {
            try arguments.requireOnly(["path", "old_text", "new_text", "replace_all"])
            let path = try writer.policy.notePath(try arguments.requiredString("path"))
            guard
                let old = try textArgument(
                    arguments, "old_text", writer, limit: writer.configuration.maxSearchBytes), !old.isEmpty
            else { throw ToolError("'old_text' must not be empty.") }
            guard let new = try textArgument(arguments, "new_text", writer) else {
                throw ToolError("Argument 'new_text' is required.")
            }
            let all = try arguments.bool("replace_all") ?? false
            if old == new { throw ToolError("'old_text' and 'new_text' are the same.") }
            let limits = EditLimits(
                maxBytes: writer.configuration.notes.maxFileBytes,
                maxReplacements: writer.configuration.maxReplacements, all: all)
            return try await writer.modify(tool: "edit_note", path: path) { current in
                try edited(current, replacing: old, with: new, limits)
            }
        }
    }
}

private struct EditMatch {
    var needle: [UInt8]
    var replacement: [UInt8]
    var matches: [Int]
}

/// What one `edit_note` may do, so that a small call cannot build a huge result.
struct EditLimits {
    var maxBytes: Int
    var maxReplacements: Int
    /// Replace every occurrence (otherwise `old` must be unique).
    var all = false
}

/// `current` with `old` replaced by `new`. Compared by the exact characters (no Unicode normalization). `old` and
/// `new` written with `\n` match a note with `\r\n` (and get its line endings); the rest of the note keeps its own.
/// The work is linear in the size of the note (one search, one pass to build the result), and the size of the result
/// is known, and checked, before it is built.
func edited(_ current: String, replacing old: String, with new: String, _ limits: EditLimits) throws -> NoteChange {
    let all = limits.all
    let ending = NoteText.dominantLineEnding(of: current)
    var candidates = [(withEnding(old, ending), withEnding(new, ending))]
    if candidates[0].0 != old || candidates[0].1 != new { candidates.append((old, new)) }
    let text = Array(current.utf8)
    var chosen: EditMatch?
    for (wanted, replacement) in candidates {
        let needle = Array(wanted.utf8)
        let matches = findAll(needle, in: text, limit: limits.maxReplacements + 1)
        if !matches.isEmpty {
            chosen = EditMatch(needle: needle, replacement: Array(replacement.utf8), matches: matches)
            break
        }
    }
    guard let chosen else {
        throw ToolError("'old_text' was not found in the note. Read the note again and copy the text exactly.")
    }
    let (needle, replacement, matches) = (chosen.needle, chosen.replacement, chosen.matches)
    if matches.count > 1 && !all {
        let times = matches.count > limits.maxReplacements ? "many times" : "\(matches.count) times"
        throw ToolError(
            "'old_text' appears \(times). Add surrounding text to make it unique, or set replace_all.")
    }
    if matches.count > limits.maxReplacements {
        throw ToolError(
            "'old_text' appears more than \(limits.maxReplacements) times. Use a longer text or several smaller edits.")
    }
    let used = all ? matches : [matches[0]]
    let size = text.count + used.count * (replacement.count - needle.count)
    guard size <= limits.maxBytes else {
        throw ToolError("The note would be larger than \(limits.maxBytes) bytes after this edit. Nothing was changed.")
    }
    var out: [UInt8] = []
    out.reserveCapacity(size)
    var position = 0
    for match in used {
        out += text[position..<match]
        out += replacement
        position = match + needle.count
    }
    out += text[position...]
    let result = String(bytes: out, encoding: .utf8) ?? current
    let count = used.count
    return NoteChange(
        text: result,
        summary:
            "replaced \(count) occurrence\(count == 1 ? "" : "s") (\(needle.count) -> \(replacement.count) bytes)",
        extra: ["replacements": .int(count)])
}

/// The offsets of the non-overlapping occurrences of `needle` in `text` (Knuth-Morris-Pratt, linear), at most `limit`.
private func findAll(_ needle: [UInt8], in text: [UInt8], limit: Int) -> [Int] {
    guard !needle.isEmpty, needle.count <= text.count else { return [] }
    var failure = [Int](repeating: 0, count: needle.count)
    var matched = 0
    for index in 1..<needle.count {
        while matched > 0 && needle[index] != needle[matched] { matched = failure[matched - 1] }
        if needle[index] == needle[matched] { matched += 1 }
        failure[index] = matched
    }
    var found: [Int] = []
    matched = 0
    for (index, byte) in text.enumerated() {
        while matched > 0 && byte != needle[matched] { matched = failure[matched - 1] }
        if byte == needle[matched] { matched += 1 }
        if matched == needle.count {
            found.append(index + 1 - needle.count)
            if found.count >= limit { break }
            matched = 0  // the next occurrence may not overlap this one
        }
    }
    return found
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
        try await writer.call(tool: "move_note", arguments, pathKey: "from", destinationKey: "to") {
            try arguments.requireOnly(["from", "to", "update_links"])
            let from = try writer.policy.notePath(try arguments.requiredString("from"), role: "'from'")
            let to = try writer.policy.notePath(try arguments.requiredString("to"), role: "'to'")
            let links = try arguments.bool("update_links") ?? true
            return try await writer.move(from: from, to: to, updateLinks: links)
        }
    }
}

extension NoteWriter {
    /// The plan of a move: made from the index (brought up to date first), cut to what an agent may write to.
    private func movePlan(
        from: String, to: String, updateLinks: Bool, isDirectory: Bool
    ) async throws -> (plan: LinkChangePlan, skipped: Bool) {
        try await requireEverythingSaved()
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
            try policy.allowed(move.from, isDirectory: isDirectory && move.from == from)
            try policy.allowed(move.to, isDirectory: isDirectory && move.to == to)
        }
        var skipped = false
        plan.edits = plan.edits.filter { edit in
            let allowed = (try? policy.allowed(edit.path, writing: false)) != nil
            if !allowed { skipped = true }
            return allowed
        }
        try limit(&plan, updateLinks: updateLinks)
        return (plan, skipped)
    }

    /// The attachments that go along with a moved note (a diagram source may be open in an editor) are saved first as
    /// well. What the editors hold then decides which attachments may go (an include typed in a diagram keeps it in
    /// place), so the plan is made again from what is saved.
    private func settledMovePlan(
        from: String, to: String, updateLinks: Bool, isDirectory: Bool
    ) async throws -> (plan: LinkChangePlan, skipped: Bool) {
        var result = try await movePlan(from: from, to: to, updateLinks: updateLinks, isDirectory: isDirectory)
        var settled: Set<String> = []
        for _ in 0..<2 {
            let attachments = result.plan.moves.map(\.from).filter { $0 != from && !settled.contains($0) }
            if attachments.isEmpty { break }
            await configuration.settle?(attachments)
            settled.formUnion(attachments)
            result = try await movePlan(from: from, to: to, updateLinks: updateLinks, isDirectory: isDirectory)
        }
        return result
    }

    func move(
        from: String, to: String, updateLinks: Bool, tool: String = "move_note"
    ) async throws -> WriteDone {
        try policy.existing(from)
        try policy.allowed(to)
        return try await moveChecked(from: from, to: to, updateLinks: updateLinks, tool: tool, what: "a note")
    }

    /// The move of a note, a file or a folder whose paths the caller has checked (`what` is told in the summary).
    /// `isDirectory` makes the policy treat both paths as folders (and `from` is saved by the caller).
    func moveChecked(
        from: String, to: String, updateLinks: Bool, tool: String, what: String, isDirectory: Bool = false,
        verify: (@Sendable () throws -> Void)? = nil
    ) async throws -> WriteDone {
        if from == to { throw ToolError("'from' and 'to' are the same.") }
        if !isDirectory { await configuration.settle?([from]) }
        // Anything at the new path, under any spelling of its names, is in the way. The note itself is not (a change
        // of letter case only is a rename of the same file on a case-insensitive volume).
        if try policy.entries(like: to).contains(where: { $0 != from }) {
            throw ToolError("Something already exists at the new path.")
        }
        let (plan, skipped) = try await settledMovePlan(
            from: from, to: to, updateLinks: updateLinks, isDirectory: isDirectory)
        let notes = configuration.notes
        let refactor = LinkRefactor(vault: notes.vault, index: notes.index)
        let links = plan.rewrittenLinkCount
        let moved = plan.moves.count - 1
        var summary = "moved \(what)"
        if links > 0 {
            summary += ", updated \(links) link\(links == 1 ? "" : "s") in \(plan.changedNoteCount) note(s)"
        }
        if moved > 0 && what == "a note" { summary += ", moved \(moved) attachment(s) with it" }
        var extra: [String: JSONValue] = [
            "updatedLinks": .int(links), "updatedNotes": .int(plan.changedNoteCount), "movedAttachments": .int(moved),
        ]
        if skipped {
            extra["warning"] =
                "Some links to the note were not updated: the notes that hold them are not available to agents."
        }
        if actor.proposalsOnly {
            return try await propose(
                tool: tool, path: from, destination: to, old: "", new: "", summary: summary, showsDiff: false)
        }
        // The notes that are rewritten go to the history first (their old text), then everything happens in one step.
        var versions: [String] = []
        for edit in plan.edits {
            // The old text of each rewritten note goes to the history before anything changes.
            let saved: String?
            do {
                // The bytes the note had, with the BOM that the plan keeps apart (a restore must give them back).
                let data = Data(((edit.hadBOM ? "\u{FEFF}" : "") + edit.originalText).utf8)
                saved = try await configuration.history.preserve(
                    path: edit.path, data: data, tool: "move_note", client: actor.client, protecting: versions)
            } catch {
                configuration.log("history failed for move_note: \(error)")
                throw ToolError("The version history is not available, so nothing was moved.")
            }
            if let saved { versions.append(saved) }
            // Locked since the plan was made? Then the plain text just kept must not stay, and nothing moves.
            try await recheck(edit.path, saved: saved)
        }
        try Task.checkCancellation()
        let planned = plan
        let receipt: LinkChangeReceipt
        do {
            let policy = policy
            receipt = try await configuration.serializer.exclusively {
                // Everything the plan touches is looked at again right before it happens: what came meanwhile (a
                // locked note, a protected folder, e.g. by sync) must not be moved or rewritten.
                for move in planned.moves {
                    try policy.allowed(move.from, isDirectory: isDirectory && move.from == from)
                    try policy.allowed(move.to, isDirectory: isDirectory && move.to == to)
                }
                for edit in planned.edits { try policy.allowed(edit.path) }
                try verify?()
                return try Self.withJournals(of: planned, in: notes.vault) { try refactor.apply(planned) }
            }
        } catch let error as LinkRefactorError {
            throw Self.describe(error)
        } catch let error as VaultError {
            throw Self.describe(error)
        }
        await configuration.moved?(receipt, from, to)
        // Every rewritten note has a version in the history (its text before the move), listed here and in the audit
        // log, so the whole move can be taken back: restore each version, then move the note back.
        if !versions.isEmpty { extra["versions"] = .array(versions.map { .string($0) }) }
        var done = WriteDone(outcome: .applied, path: from, destination: to, summary: summary, extra: extra)
        done.version = versions.isEmpty ? nil : versions.joined(separator: ",")
        return done
    }

    /// `update_links: false` leaves only the move of the note itself in the plan: no link is rewritten (not even the
    /// ones in the note) and no attachment goes with it. Otherwise a plan that rewrites too many notes is refused.
    private func limit(_ plan: inout LinkChangePlan, updateLinks: Bool) throws {
        if !updateLinks {
            plan.edits = []
            plan.moves = plan.moves.filter { $0.reason == .requested }
            plan.movedFolderNotes = [:]
        } else if plan.edits.count > configuration.maxRewrittenNotes {
            throw ToolError(
                "This move would rewrite links in \(plan.edits.count) notes (the limit is "
                    + "\(configuration.maxRewrittenNotes)). Nothing was moved. Set update_links to false to move "
                    + "only the file, or ask the owner to move it in the app.")
        }
    }

    static func describe(_ error: LinkRefactorError) -> Error {
        switch error {
        case .notFound: return ToolError("Note not found.")
        case .destinationExists: return ToolError("Something already exists at the new path.")
        case .invalidDestination: return ToolError("This is not a valid new path for the note.")
        case .movedIntoItself: return ToolError("A note cannot be moved into itself.")
        case .planChanged:
            return WriteConflict(message: "A note changed while the move was prepared. Nothing was moved; try again.")
        case .rewriteFailed: return ToolError("The note could not be moved. Nothing was changed.")
        case .failed(_, _, let rolledBack):
            return ToolError(
                rolledBack
                    ? "The note could not be moved. The steps made before the failure were undone."
                    : "The move failed half way and could not be fully undone: some notes or files may have changed. "
                        + "Tell the owner of the vault, the history has the old text of the rewritten notes.")
        }
    }
}
