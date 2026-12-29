import Foundation
import MarkdownKit
import VaultKit

// What programs outside the app write with (#1046): the results of the write tools they rely on, the quick capture and
// a new entry of a journal.

extension MCPTool {
    /// The write tool with the schema of its result, and with the `link` of the note it wrote.
    func forPrograms(_ writer: NoteWriter) -> MCPTool {
        guard let schema = OutputSchema.writes[name] else { return self }
        var tool = self
        let handler = handler
        tool.outputSchema = schema
        tool.handler = { arguments in
            let output = try await handler(arguments)
            guard let path = output.structured["path"]?.stringValue else { return output }
            return output.linked(to: path, writer.configuration.notes, writer.access)
        }
        return tool
    }
}

extension ToolOutput {
    /// With the `link` of the note at `path`, by the ID in its file: the index may not know the note yet.
    func linked(to path: String, _ configuration: NoteToolsConfiguration, _ access: NoteAccess) -> ToolOutput {
        guard configuration.linksNotes, var object = structured.objectValue, access.canReveal(path),
            let text = try? configuration.vault.readNote(at: path, maxBytes: configuration.maxFileBytes),
            let link = configuration.link(noteID: MarkdownDocument(text).frontmatter?.noteID)
        else { return self }
        object["link"] = link
        var output = ToolOutput(.object(object))
        output.structuredOnly = structuredOnly.union(["link"])
        return output
    }
}

extension NoteWriter {
    /// Where `create_note` puts the note: at 'path', or in the inbox under 'title' or the next free number of it, like
    /// a capture of the app.
    func newNotePath(_ arguments: ToolArguments) throws -> String {
        guard let title = try arguments.string("title") else {
            return try policy.notePath(try arguments.requiredString("path"))
        }
        guard try arguments.string("path") == nil else { throw ToolError("Give either 'path' or 'title'.") }
        // Characters that do not work in links or on other systems are dropped, like in the app.
        let forbidden = CharacterSet(charactersIn: "[]#^|\\/:*?\"<>").union(.controlCharacters)
        var name = String(String.UnicodeScalarView(title.unicodeScalars.filter { !forbidden.contains($0) }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") { name.removeFirst() }
        name = Self.truncated(String(name.prefix(120)), bytes: 200).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw ToolError("'title' has nothing that can be the name of a note.") }
        let inbox = vault.folder(for: .inbox) ?? configuration.inboxFolder
        for number in 1..<1000 {
            let file = number == 1 ? "\(name).md" : "\(name) \(number).md"
            if try !isTaken(file, in: inbox) { return try policy.notePath(VaultPath.join(inbox, file)) }
        }
        throw ToolError("Every name of this title is taken.")
    }

    /// True when the folder has the note, a locked one of the name, or a placeholder of either that iCloud has not
    /// downloaded.
    private func isTaken(_ file: String, in folder: String) throws -> Bool {
        let names = [file, file + Vault.lockedSuffix]
        return try (names + names.map(CloudPlaceholder.name(for:))).contains {
            try !policy.entries(like: VaultPath.join(folder, $0)).isEmpty
        }
    }
}

// MARK: - capture

func captureTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "capture", title: "Quick capture",
        description:
            "Adds a text as a new paragraph at the end of the quick note of the vault, the note of the capture window "
            + "of the app. For a thought to sort later; use add_task for a task and create_note for a note.",
        inputSchema: objectSchema(
            ["text": ["type": "string", "description": "The Markdown to add.", "minLength": 1]], required: ["text"]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "capture", arguments) {
            try arguments.requireOnly(["text"])
            let text = try filledText(arguments, writer)
            let vault = writer.vault
            let stored = vault.loadQuickNote()
            let inbox = vault.folder(for: .inbox) ?? writer.configuration.inboxFolder
            guard let note = stored ?? writer.configuration.quickNoteName.map({ VaultPath.join(inbox, $0) }) else {
                throw ToolError("This vault has no quick note yet. Choose it in the Note62 app.")
            }
            let path = try writer.policy.notePath(note)
            try writer.policy.allowed(path)
            let done: WriteDone
            if try writer.exists(path) {
                done = try await writer.modify(tool: "capture", path: path) { current in
                    let ending = NoteText.dominantLineEnding(of: current)
                    let isSeparated = current.isEmpty || current.hasSuffix(ending + ending)
                    let isEnded = current.hasSuffix(ending)
                    // An empty line, so that the text does not continue a list or a paragraph.
                    let start = isSeparated ? "" : isEnded ? "\n" : "\n\n"
                    return try appended(start + text, to: current, heading: nil)
                }
            } else {
                done = try await writer.create(
                    tool: "capture", path: path, text: NoteText.normalized(text) + "\n",
                    summary: "created the quick note (\(text.utf8.count) bytes)")
            }
            // The note stays the quick note when it is moved or the language of the app changes, like after the first
            // use of the window.
            if stored == nil, done.outcome == .applied { _ = try? vault.adoptQuickNote(path) }
            return done
        }
    }
}

/// 'text' without blank lines at its end; there must be something in it.
private func filledText(_ arguments: ToolArguments, _ writer: NoteWriter) throws -> String {
    let text = (try textArgument(arguments, "text", writer) ?? "").replacing(/\s+$/, with: "")
    guard !text.isEmpty else { throw ToolError("Argument 'text' is required.") }
    return text
}

// MARK: - add_journal_entry

func addJournalEntryTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "add_journal_entry", title: "New journal entry",
        description:
            "Adds a new entry to a journal of list_journals. An entry that is there is never changed. In a locked "
            + "journal the entry is stored encrypted, without unlocking it. Without the keys nothing is written, and "
            + "the entry has to be written in the app.",
        inputSchema: objectSchema(
            [
                "journal": ["type": "string", "description": "The 'id' of the journal from list_journals."],
                "text": ["type": "string", "description": "The Markdown of the entry.", "minLength": 1],
                "date": ["type": "string", "description": "The day, 'YYYY-MM-DD' (default: today)."],
            ], required: ["journal", "text"]),
        readOnly: false
    ) { arguments in
        var state = VisibleJournal.State.open
        var output = try await writer.call(tool: "add_journal_entry", arguments, pathKey: "journal") {
            try arguments.requireOnly(["journal", "text", "date"])
            let id = try arguments.requiredString("journal")
            let text = try filledText(arguments, writer) + "\n"
            let date = try entryDate(arguments, writer)
            let journals = try visibleJournals(writer.configuration.notes, writer.access)
            guard let journal = journals.first(where: { JournalStore.identifier(for: $0.path) == id }) else {
                throw ToolError("Journal not found. List the journals again.")
            }
            var done = try await writer.addEntry(text, on: date, to: journal)
            state = done.path.hasSuffix(Vault.lockedSuffix) ? .locked : journal.state
            done.extra = [
                "journal": .string(VaultPath.name(of: journal.path)), "state": .string(state.rawValue),
                "date": .string(date.description),
            ]
            return done
        }
        // Where a journal lies that the caller may not read is not told.
        if state != .open, var object = output.structured.objectValue {
            object["path"] = nil
            output.structured = .object(object)
        }
        return output
    }
}

private func entryDate(_ arguments: ToolArguments, _ writer: NoteWriter) throws -> JournalDate {
    if let text = try arguments.string("date") {
        guard let date = JournalDate(text) else { throw ToolError("'date' must be a real day as 'YYYY-MM-DD'.") }
        return date
    }
    guard let date = JournalDate(try currentDay(writer.configuration.notes).description) else {
        throw ToolError("The current date is out of range.")
    }
    return date
}

extension NoteWriter {
    fileprivate func addEntry(
        _ text: String, on date: JournalDate, to journal: VisibleJournal
    ) async throws -> WriteDone {
        let summary = "added a journal entry (\(text.utf8.count) bytes)"
        try policy.checkText(text, limit: configuration.notes.maxFileBytes)
        let depth = VaultPath.components(journal.path).count
        // Entries in subfolders count too, so the numbers of a day tell their order.
        let names = try vault.scan(subtree: journal.path).files.compactMap { file in
            JournalEntryName.entry(at: VaultPath.components(file.path).dropFirst(depth).joined(separator: "/"))?
                .fileName
        }
        let name = JournalEntryName.new(on: date, among: names, isProtected: journal.state == .locked)
        let path = VaultPath.join(journal.path, name)
        // The app writes the entry without the checks of `create`, and nobody would see it under an excluded name.
        guard !access.isExcluded(path) else { throw ToolError(WritePolicy.unavailable) }
        // A proposal is a readable note in the inbox: not for a journal the caller may not read.
        if let add = configuration.addJournalEntry, !actor.proposalsOnly {
            return WriteDone(outcome: .applied, path: try await add(journal.path, date, text), summary: summary)
        }
        guard journal.state == .open else { throw ToolError(NoteWriteConfiguration.entryNeedsApp) }
        return try await create(
            tool: "add_journal_entry", path: path, text: NoteText.normalized(text),
            summary: summary)
    }
}
