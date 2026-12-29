import Foundation
import MarkdownKit
import VaultKit

// `get_daily_note` (docs/08, docs/03, #681, part 6): the daily note of today or of a given day, optionally created the
// way the app creates it (the template of the daily notes, else a heading with the date). The place and the name of the
// note come from the settings of the vault (the role Journal, `dailyFormat`, `dailyTemplate`), so they are the same as
// in the app. A note that is created goes through the same checks, history and audit log as `create_note`.

/// The tool of a caller that may only read: whether the note exists. It tells no more than `read_note` does.
func readDailyNoteTool(_ configuration: NoteToolsConfiguration, _ access: NoteAccess) -> MCPTool {
    MCPTool(
        name: "get_daily_note", title: "Get the daily note",
        description:
            "The 'path' of the daily note of today or of the day 'date' ('YYYY-MM-DD') and whether it 'exists'; "
            + "read_note gives its text. It cannot be created without the write permission.",
        inputSchema: objectSchema(
            [
                "date": ["type": "string", "description": "The day, 'YYYY-MM-DD'. Default: today."],
                "create": ["type": "boolean", "description": "Refused here: it needs the write permission."],
            ].merging(TextWindow.properties(configuration)) { first, _ in first }),
        outputSchema: OutputSchema.dailyNote
    ) { arguments in
        // The window of the text is allowed, so that a call is the same with and without the permission.
        try arguments.requireOnly(["date", "create", "start_character", "max_characters"])
        if try arguments.bool("create") == true {
            throw ToolError("Creating the daily note needs the write permission. Nothing was created.")
        }
        let path = try access.notePath(try DailyPlan(arguments, configuration).path)
        guard !access.isHidden(path) else { throw ToolError(WritePolicy.unavailable) }
        if access.hasLockedTwin(path) { throw ToolError(lockedMessage) }
        let file = try configuration.vault.url(for: path)
        let exists = FileManager.default.fileExists(atPath: file.path)
        if exists, !access.canReveal(path) { throw ToolError(lockedMessage) }
        return ToolOutput(["path": .string(path), "exists": .bool(exists)]).linked(to: path, configuration, access)
    }
}

func getDailyNoteTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "get_daily_note", title: "Get the daily note",
        description:
            "Returns the daily note of today or of the day 'date' ('YYYY-MM-DD'): its 'path', whether it 'exists' "
            + "and its 'content' and 'version'. With 'create' true a missing note is created first, from the "
            + "template of the daily notes of the vault, or with the date as a heading. Without 'create' nothing "
            + "is changed. Fails when daily notes are switched off in the vault, and for a daily note that is "
            + "locked or lies in a protected folder. A long text is cut at 'max_characters' and continues at "
            + "'nextStartCharacter' ('start_character').",
        inputSchema: objectSchema(
            [
                "date": ["type": "string", "description": "The day, 'YYYY-MM-DD'. Default: today."],
                "create": [
                    "type": "boolean", "description": "Create the note when it does not exist (default false).",
                ],
            ].merging(TextWindow.properties(writer.configuration.notes)) { first, _ in first }),
        readOnly: false
    ) { arguments in
        try arguments.requireOnly(["date", "create", "start_character", "max_characters"])
        let plan = try writer.dailyPlan(arguments)
        guard try arguments.bool("create") == true, !(try writer.exists(plan.path)) else {
            return try writer.dailyAnswer(plan, arguments)
        }
        let output = try await writer.call(tool: "get_daily_note", arguments, pathKey: "date") {
            // The text as it is stored, with the stable ID the note gets, so the content and the version match it.
            let text = writer.stableID(of: try writer.dailyText(plan), replacing: nil, at: plan.path)
            let window = try TextWindow(text, arguments, writer.configuration.notes)
            var done = try await writer.create(
                tool: "get_daily_note", path: plan.path, text: text,
                summary: "created the daily note (\(text.utf8.count) bytes)")
            done.extra = ["exists": .bool(done.outcome == .applied), "created": .bool(done.outcome == .applied)]
            if done.outcome == .applied {
                window.add(to: &done.extra)
                done.extra["version"] = .string(noteVersion(of: text))
            }
            return done
        }
        return output
    }
}

/// Which note is meant, and what it would be made from.
struct DailyPlan {
    var path: String
    var date: Date
    var title: String
    var settings: VaultSettings
    var calendar: Calendar

    init(_ arguments: ToolArguments, _ configuration: NoteToolsConfiguration) throws {
        let vault = configuration.vault
        vault.refreshFolderRoles(replayingMoves: false)
        guard !vault.folderRoles.isUnused(.journal) else {
            throw ToolError("Daily notes are switched off in this vault.")
        }
        calendar = NoteDates.calendar
        calendar.timeZone = configuration.timeZone
        let day: Date
        if let text = try arguments.string("date") {
            let parts = text.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
                let year = Int(parts[0]), let month = Int(parts[1]), let dayOfMonth = Int(parts[2]),
                let date = calendar.date(from: DateComponents(year: year, month: month, day: dayOfMonth, hour: 12)),
                calendar.dateComponents([.year, .month, .day], from: date)
                    == DateComponents(year: year, month: month, day: dayOfMonth)
            else { throw ToolError("'date' must be a real day as 'YYYY-MM-DD'.") }
            day = date
        } else {
            day = configuration.clock()
        }
        settings = vault.resolvingFolderRoles(VaultSettings.load(from: vault))
        date = day
        path = DailyNote.path(for: day, settings: settings, calendar: calendar)
        title = DailyNote.title(for: day, settings: settings, calendar: calendar)
    }
}

extension NoteWriter {
    fileprivate func dailyPlan(_ arguments: ToolArguments) throws -> DailyPlan {
        var plan = try DailyPlan(arguments, configuration.notes)
        plan.path = try policy.notePath(plan.path)
        try policy.allowed(plan.path, writing: false)
        return plan
    }

    /// The answer for a note that exists, or that does not and is not asked to be created.
    fileprivate func dailyAnswer(_ plan: DailyPlan, _ arguments: ToolArguments) throws -> ToolOutput {
        var result: [String: JSONValue] = ["path": .string(plan.path)]
        if try exists(plan.path) {
            try policy.existing(plan.path, writing: false)
            let text = try read(plan.path)
            result["exists"] = true
            try TextWindow(text, arguments, configuration.notes).add(to: &result)
            result["version"] = .string(noteVersion(of: text))
        } else {
            result["exists"] = false
            result["note"] = "The daily note does not exist yet. Call again with create: true to create it."
        }
        return ToolOutput(.object(result))
    }

    /// The text of a new daily note: the template of the daily notes when it is set and can be read, else the date as
    /// a heading.
    fileprivate func dailyText(_ plan: DailyPlan) throws -> String {
        let settings = plan.settings
        let template = settings.dailyTemplate.flatMap { dailyTemplatePath($0, settings) }
        if let template, let source = try? read(template) {
            let now = configuration.notes.clock()
            let rendered = NoteTemplate.render(
                source, title: plan.title, date: plan.date, now: now, settings: settings, calendar: plan.calendar)
            // The note never takes the stable ID of its template (docs/02, "New notes").
            return NoteText.normalized(NoteIdentity.visibleText(rendered.text))
        }
        return NoteText.normalized("# \(plan.title)\n")
    }

    /// The template a setting names, found the way the app finds it (`VaultSession.resolveTemplate`): among the notes of
    /// the templates folder, subfolders included, by the vault path, else by the name, else by the path plus `.md`
    /// (letter case is ignored). A template the agent may not read does not count.
    private func dailyTemplatePath(_ reference: String, _ settings: VaultSettings) -> String? {
        let folder = TemplatesFolder(settings.templatesFolder, in: vault).path
        guard let tree = try? vault.scan(subtree: folder) else { return nil }
        let all = tree.notes.filter { (try? policy.existing($0.path, writing: false)) != nil }
            .map { (path: $0.path, name: String($0.name.dropLast(3))) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let key = VaultPath.folded(reference)
        return all.first { VaultPath.folded($0.path) == key }?.path
            ?? all.first { VaultPath.folded($0.name) == key }?.path
            ?? all.first { VaultPath.folded($0.path) == VaultPath.folded(reference + ".md") }?.path
    }
}
