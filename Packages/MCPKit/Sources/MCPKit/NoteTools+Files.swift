import Foundation
import IndexKit
import VaultKit

private typealias Config = NoteToolsConfiguration
private typealias Access = NoteAccess

// MARK: - read_note

func readNoteTool(_ config: NoteToolsConfiguration, _ access: NoteAccess) -> MCPTool {
    MCPTool(
        name: "read_note", title: "Read a note",
        description:
            "The Markdown text of a note (with its frontmatter), whole or a range of lines or one section under a "
            + "heading. Long notes are cut at 'max_characters'; the result then says where to continue "
            + "('nextStartLine', and 'nextStartCharacter' when the cut fell inside a line). Lines and characters "
            + "are 1-based. The result has the 'version' of the whole note: pass it to write_note (or insert_into_note, "
            + "set_properties) so that a change made meanwhile is not overwritten. A locked note cannot be read.",
        inputSchema: objectSchema(
            [
                "path": ["type": "string", "description": "Vault-relative path of the note, e.g. 'Projects/Plan.md'."],
                "heading": [
                    "type": "string",
                    "description":
                        "Only the section under the heading with this text (up to the next heading of the same or a higher level).",
                ],
                "start_line": ["type": "integer", "minimum": 1, "description": "First line to return (default 1)."],
                "end_line": [
                    "type": "integer", "minimum": 1, "description": "Last line to return (default: the end).",
                ],
                "start_character": [
                    "type": "integer", "minimum": 1,
                    "description":
                        .string(
                            "With 'start_line': the first character of that line to return (default 1). Use it "
                                + "with 'nextStartCharacter' to read a line that is longer than 'max_characters'."),
                ],
                "max_characters": [
                    "type": "integer", "minimum": 1, "maximum": .int(config.maxNoteCharacters),
                    "description": "Cut the text here (default \(config.defaultNoteCharacters)).",
                ],
            ], required: ["path"]),
        outputSchema: OutputSchema.note
    ) { arguments in
        try await readNote(arguments, config, access)
    }
}

// MARK: - get_outline

func outlineNoteTool(_ config: NoteToolsConfiguration, _ access: NoteAccess) -> MCPTool {
    MCPTool(
        name: "get_outline", title: "Outline of a note",
        description:
            "The headings of a note with their level (1-6) and 1-based line, and the line the section of each one ends "
            + "on, without reading the text. Use it to find the place for insert_into_note or the heading for "
            + "read_note. Also gives the 'version' of the note and where the frontmatter ends. Long outlines come in pages "
            + "(limit, cursor). Locked notes have no outline.",
        inputSchema: objectSchema(
            ["path": pathProperty, "limit": Paging.limitProperty(config), "cursor": Paging.cursorProperty],
            required: ["path"])
    ) { arguments in
        try arguments.requireOnly(["path", "limit", "cursor"])
        let paging = try Paging(arguments, configuration: config)
        let requested = try access.notePath(try arguments.requiredString("path"))
        let notFound = ToolError("Note not found: \(requested)")
        if access.isHidden(requested) { throw notFound }
        if NoteAccess.isLocked(requested) { throw ToolError(lockedMessage) }
        guard NoteAccess.isNote(requested) else { throw ToolError("Only Markdown notes (.md) can be read.") }
        let indexed = try await config.index.note(atPath: requested)
        let path = indexed?.path ?? requested
        if access.isHidden(path) { throw notFound }
        if access.hasLockedTwin(path) { throw ToolError(lockedMessage) }
        let text = try readText(path, indexed?.size, config, notFound: notFound)
        let lines = splitLines(NoteText.normalized(text))
        let headings = headingLines(of: lines)
        let ends = sectionEnds(of: headings, total: lines.count)
        let items = headings.indices.map { index -> JSONValue in
            let heading = headings[index]
            let end = ends[index]
            return .object([
                "level": .int(heading.level), "title": .string(heading.title), "line": .int(heading.line + 1),
                "endLine": .int(end),
            ])
        }
        let page = paging.slice(items)
        var result: [String: JSONValue] = [
            "path": .string(path), "version": .string(noteVersion(of: text)), "totalLines": .int(lines.count),
            "headings": .array(page.page),
        ]
        if let next = page.next { result["nextCursor"] = .string(next) }
        let frontmatter = frontmatterEnd(of: lines)
        if frontmatter > 0 { result["frontmatterEndLine"] = .int(frontmatter) }
        return ToolOutput(.object(result))
    }
}

private struct LineRange {
    var first: Int
    var last: Int
    var heading: String?
}

private func readNote(_ arguments: ToolArguments, _ config: Config, _ access: Access) async throws -> ToolOutput {
    try arguments.requireOnly(["path", "heading", "start_line", "end_line", "start_character", "max_characters"])
    let requested = try access.notePath(try arguments.requiredString("path"))
    let heading = try arguments.string("heading")
    let start = try arguments.int("start_line", in: 1...Int.max)
    let end = try arguments.int("end_line", in: 1...Int.max)
    let budget =
        try arguments.int("max_characters", in: 1...config.maxNoteCharacters)
        ?? config.defaultNoteCharacters
    let startCharacter = try arguments.int("start_character", in: 1...Int.max)
    if heading != nil && (start != nil || end != nil || startCharacter != nil) {
        throw ToolError("Use either 'heading' or 'start_line'/'end_line'/'start_character', not both.")
    }
    if startCharacter != nil && start == nil { throw ToolError("'start_character' needs 'start_line'.") }
    if let start, let end, end < start { throw ToolError("'end_line' must not be before 'start_line'.") }

    let notFound = ToolError("Note not found: \(requested)")
    if access.isHidden(requested) { throw notFound }
    if NoteAccess.isLocked(requested) { throw ToolError(lockedMessage) }
    guard NoteAccess.isNote(requested) else { throw ToolError("Only Markdown notes (.md) can be read.") }
    let indexed = try await config.index.note(atPath: requested)
    let path = indexed?.path ?? requested
    if access.isHidden(path) { throw notFound }
    if access.hasLockedTwin(path) { throw ToolError(lockedMessage) }

    let text = try readText(path, indexed?.size, config, notFound: notFound)
    try Task.checkCancellation()
    let lines = splitLines(NoteText.normalized(text))
    let range = try lineRange(lines, heading: heading, start: start, end: end)
    let offset = (startCharacter ?? 1) - 1
    if !lines.isEmpty, offset > lines[range.first].count {
        throw ToolError("'start_character' is beyond the end of the line (\(lines[range.first].count) characters).")
    }
    let chunk = takeLines(lines, range, budget: budget, byteBudget: config.maxResultBytes, offset: offset)

    var result: [String: JSONValue] = [
        "path": .string(path),
        "title": .string(indexed?.title ?? String(VaultPath.name(of: path).dropLast(3))),
        "version": .string(noteVersion(of: text)),
        "totalLines": .int(lines.count),
        "startLine": .int(lines.isEmpty ? 0 : range.first + 1),
        "endLine": .int(lines.isEmpty ? 0 : chunk.lastLine),
        "text": .string(chunk.lines.joined(separator: "\n")),
        "truncated": .bool(chunk.taken < range.last || chunk.nextCharacter != nil),
    ]
    if offset > 0 { result["startCharacter"] = .int(offset + 1) }
    if let next = chunk.nextCharacter {
        result["nextStartLine"] = .int(chunk.taken + 1)
        result["nextStartCharacter"] = .int(next)
        result["lastLineCut"] = true
    } else if chunk.taken < range.last {
        result["nextStartLine"] = .int(chunk.taken + 1)
    }
    if let title = range.heading { result["heading"] = .string(title) }
    result["link"] = config.link(noteID: indexed?.stableID)
    var output = ToolOutput(.object(result))
    output.structuredOnly = ["link"]
    return output
}

/// The 0-based half-open range of lines the caller asked for.
private func lineRange(_ lines: [Substring], heading: String?, start: Int?, end: Int?) throws -> LineRange {
    if let heading {
        guard let found = section(of: lines, heading: heading) else { throw ToolError("Heading not found: \(heading)") }
        return LineRange(first: found.start, last: found.end, heading: found.title)
    }
    // An empty note has no lines to start at: any start is the (empty) beginning.
    let first = lines.isEmpty ? 0 : (start ?? 1) - 1
    if !lines.isEmpty && first >= lines.count {
        throw ToolError("'start_line' is beyond the end of the note (\(lines.count) lines).")
    }
    return LineRange(first: first, last: min(end ?? lines.count, lines.count), heading: nil)
}

private struct Chunk {
    var lines: [String] = []
    /// The index after the last line taken completely.
    var taken: Int
    /// The 1-based number of the last line with text in the result (a cut line counts).
    var lastLine: Int
    /// When the result ends inside the line at index `taken`: the 1-based character to continue at.
    var nextCharacter: Int?
}

/// The bytes a text takes inside a serialized JSON string.
func serializedBytes(_ text: some StringProtocol) -> Int {
    JSONValue.string(String(text)).serializedString().utf8.count - 2
}

/// Takes whole lines while both budgets allow (`budget` characters, `byteBudget` bytes of serialized text); the
/// first line is cut if it alone is longer, and the chunk then says where to continue inside it.
private func takeLines(_ lines: [Substring], _ range: LineRange, budget: Int, byteBudget: Int, offset: Int) -> Chunk {
    var chunk = Chunk(taken: range.first, lastLine: range.first)
    var used = 0
    var bytes = 0
    while chunk.taken < range.last {
        let start = chunk.taken == range.first ? offset : 0
        let text = lines[chunk.taken].dropFirst(start)
        let cost = text.count + 1
        let size = serializedBytes(text) + 2
        if used + cost <= budget && bytes + size <= byteBudget {
            chunk.lines.append(String(text))
            used += cost
            bytes += size
            chunk.taken += 1
            chunk.lastLine = chunk.taken
            continue
        }
        if chunk.lines.isEmpty {
            var count = 0
            var characters = 0
            var cutBytes = 0
            for character in text {
                let width = serializedBytes(String(character))
                if count > 0 && (characters + 1 > budget || cutBytes + width > byteBudget) { break }
                characters += 1
                cutBytes += width
                count += 1
            }
            chunk.lines.append(String(text.prefix(count)))
            chunk.lastLine = chunk.taken + 1
            if count >= text.count {
                chunk.taken += 1
            } else {
                chunk.nextCharacter = start + count + 1
            }
        }
        break
    }
    return chunk
}

/// Reads the note through `Vault.readNote`, which opens it component by component with `O_NOFOLLOW` (a symbolic
/// link anywhere in the path is refused, and it cannot be swapped in between a check and the open). Nothing here
/// resolves the path with Foundation first. The size limit uses the size the index knows, and is enforced again
/// by the bounded read itself.
private func readText(_ path: String, _ indexedSize: Int?, _ config: Config, notFound: ToolError) throws -> String {
    let tooLarge = ToolError("The note is larger than \(config.maxFileBytes) bytes and is not read.")
    if let indexedSize, indexedSize > config.maxFileBytes { throw tooLarge }
    do {
        // The limit is enforced while reading, so a large or fast-growing file is never loaded whole.
        let text = try config.vault.readNote(at: path, maxBytes: config.maxFileBytes)
        // A locked note has another extension; this guards against a locked payload saved under `.md`.
        if text.drop(while: { $0 == "\u{FEFF}" }).hasPrefix("N62LOCK ") { throw ToolError(lockedMessage) }
        return text
    } catch let error as ToolError {
        throw error
    } catch VaultError.fileTooLarge {
        throw tooLarge
    } catch VaultError.notFound {
        throw notFound
    } catch VaultError.symbolicLink {
        throw notFound
    } catch VaultError.invalidPath {
        throw notFound
    } catch VaultError.notUTF8 {
        throw ToolError("The note is not valid UTF-8 text.")
    } catch {
        throw ToolError("The note cannot be read.")
    }
}

/// Lines of normalized text (`\n` only, ends with one `\n`), without the empty element after the last one.
func splitLines(_ text: String) -> [Substring] {
    guard !text.isEmpty else { return [] }
    var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    if lines.last?.isEmpty == true { lines.removeLast() }
    return lines
}

/// The lines of the section under the first heading whose text is `heading`: from the heading to the line before
/// the next heading of the same or a higher level. Headings inside fenced code are not headings.
struct Section {
    var start: Int
    var end: Int
    var title: String
    /// The first line below the heading (after the underline of a Setext heading).
    var bodyStart: Int
}

/// A heading of a note: its 0-based line, level (1-6), text and the number of lines it takes (2 for Setext).
struct HeadingLine {
    var line: Int
    var level: Int
    var title: String
    var span = 1
}

/// The line (0-based, exclusive) where the section of each heading ends: before the next heading of the same or a
/// higher level, or at `total`. One pass, so a note with many headings stays linear.
func sectionEnds(of headings: [HeadingLine], total: Int) -> [Int] {
    var ends = [Int](repeating: total, count: headings.count)
    var stack: [Int] = []
    for index in headings.indices.reversed() {
        while let top = stack.last, headings[top].level > headings[index].level { stack.removeLast() }
        if let next = stack.last { ends[index] = headings[next].line }
        stack.append(index)
    }
    return ends
}

func section(of lines: [Substring], heading: String) -> Section? {
    func key(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased().trimmingCharacters(in: .whitespaces)
    }
    func matches(_ atx: HeadingLine) -> Bool {
        key(atx.title) == key(heading)
            || key("\(String(repeating: "#", count: atx.level)) \(atx.title)") == key(heading)
    }
    let headings = headingLines(of: lines)
    guard let index = headings.firstIndex(where: matches) else { return nil }
    let open = headings[index]
    let end = sectionEnds(of: headings, total: lines.count)[index]
    return Section(start: open.line, end: end, title: open.title, bodyStart: open.line + open.span)
}

/// The headings of a note in order, without those in fenced code, in `%%` comments and in the frontmatter.
func headingLines(of lines: [Substring]) -> [HeadingLine] {
    var fence: (marker: Character, length: Int)?
    var inComment = false
    var found: [HeadingLine] = []
    let frontmatterEnd = frontmatterEnd(of: lines)
    for (number, line) in lines.enumerated() {
        if number < frontmatterEnd { continue }
        // Like the Markdown scanner: inside a `%% ... %%` comment nothing is parsed, and a comment marker inside
        // a fenced block is only text.
        if inComment {
            inComment = !closesComment(line)
            continue
        }
        let trimmed = line.drop(while: { $0 == " " })
        if line.count - trimmed.count <= 3, let marker = trimmed.first, marker == "`" || marker == "~" {
            let length = trimmed.prefix(while: { $0 == marker }).count
            if length >= 3 {
                if let open = fence {
                    // A closing fence: same character, at least as long as the opening one, nothing after it.
                    let rest = trimmed.dropFirst(length)
                    if marker == open.marker, length >= open.length, rest.allSatisfy({ $0 == " " || $0 == "\t" }) {
                        fence = nil
                    }
                    continue
                }
                if marker == "~" || !trimmed.dropFirst(length).contains("`") { fence = (marker, length) }
                continue
            }
        }
        if fence == nil { inComment = opensComment(line) }
        guard fence == nil, line.count - trimmed.count <= 3 else { continue }
        if let atx = atxHeading(trimmed) {
            found.append(HeadingLine(line: number, level: atx.level, title: atx.title))
        } else if let setext = setextHeading(trimmed, at: number, in: lines, from: frontmatterEnd) {
            found.append(HeadingLine(line: number, level: setext.level, title: setext.title, span: 2))
        }
    }
    return found
}

/// A Setext heading: a one-line paragraph underlined with `===` (level 1) or `---` (level 2).
private func setextHeading(
    _ trimmed: Substring, at number: Int, in lines: [Substring], from first: Int
) -> (level: Int, title: String)? {
    let title = trimmed.trimmingCharacters(in: .whitespaces)
    guard !title.isEmpty, number + 1 < lines.count, let lead = title.first,
        !"#>-*+|`~".contains(lead), !(lead.isNumber && (title.contains(". ") || title.contains(") ")))
    else { return nil }
    if number > first, !lines[number - 1].allSatisfy({ $0 == " " || $0 == "\t" }) { return nil }
    let underline = lines[number + 1]
    let body = underline.drop(while: { $0 == " " })
    guard underline.count - body.count <= 3, let marker = body.first, marker == "=" || marker == "-" else { return nil }
    let rest = body.drop(while: { $0 == marker })
    guard rest.allSatisfy({ $0 == " " || $0 == "\t" }) else { return nil }
    return (marker == "=" ? 1 : 2, title)
}

/// The number of lines the frontmatter takes at the start of the note (0 when there is none).
func frontmatterEnd(of lines: [Substring]) -> Int {
    func boundary(_ line: Substring, dots: Bool) -> Bool {
        let text = line.drop(while: { $0 == "\u{FEFF}" })
        let marker = text.prefix(3)
        guard marker == "---" || (dots && marker == "...") else { return false }
        return text.dropFirst(3).allSatisfy { $0 == " " || $0 == "\t" }
    }
    guard let first = lines.first, boundary(first, dots: false) else { return 0 }
    for number in 1..<max(lines.count, 1) where boundary(lines[number], dots: true) { return number + 1 }
    return 0
}

/// The `%%` markers of a line, not counting those inside inline code.
private func commentMarkerCount(_ line: Substring) -> Int {
    var text = String(line)
    if let code = try? Regex("`+[^`]*`+") { text = text.replacing(code, with: "") }
    return text.components(separatedBy: "%%").count - 1
}

/// True when a line that starts outside a comment ends inside one (an odd number of markers).
private func opensComment(_ line: Substring) -> Bool { commentMarkerCount(line) % 2 == 1 }

/// True when a line that starts inside a comment closes it (an odd number of markers).
private func closesComment(_ line: Substring) -> Bool { commentMarkerCount(line) % 2 == 1 }

private func atxHeading(_ line: Substring) -> (level: Int, title: String)? {
    let level = line.prefix(while: { $0 == "#" }).count
    guard (1...6).contains(level) else { return nil }
    let rest = line.dropFirst(level)
    guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
    var title = rest.trimmingCharacters(in: .whitespaces)
    if let closing = title.range(of: #"\s+#+$"#, options: .regularExpression) { title.removeSubrange(closing) }
    if title.allSatisfy({ $0 == "#" }) { title = "" }
    return (level, title)
}

// MARK: - list_notes

func listNotesTool(_ config: NoteToolsConfiguration, _ access: NoteAccess) -> MCPTool {
    MCPTool(
        name: "list_notes", title: "List notes",
        description:
            "The content of a folder (subfolders and notes, with titles), or the notes of a folder tree filtered by "
            + "tag or frontmatter. Locked notes are listed by name only (type 'locked'); their content is never "
            + "available. With a filter only notes that match are listed.",
        inputSchema: objectSchema([
            "folder": ["type": "string", "description": "Vault-relative folder (default: the root of the vault)."],
            "recursive": [
                "type": "boolean",
                "description":
                    "List all notes below the folder (default false; true when a tag or frontmatter filter is given).",
            ],
            "tag": ["type": "string", "description": "Only notes with this tag (without '#'); subtags count too."],
            "frontmatter_key": ["type": "string", "description": "Only notes whose frontmatter has this key."],
            "frontmatter_value": [
                "type": "string",
                "description":
                    "With 'frontmatter_key': the value must equal this text (a list matches if one item does).",
            ],
            "limit": Paging.limitProperty(config),
            "cursor": Paging.cursorProperty,
        ])
    ) { arguments in
        try arguments.requireOnly([
            "folder", "recursive", "tag", "frontmatter_key", "frontmatter_value", "limit", "cursor",
        ])
        let folder = try access.folder(try arguments.string("folder"))
        let recursive =
            try arguments.bool("recursive")
            ?? (arguments.values["tag"] != nil || arguments.values["frontmatter_key"] != nil)
        let tag = try arguments.string("tag")
        let key = try arguments.string("frontmatter_key")
        let value = try arguments.string("frontmatter_value")
        if value != nil && key == nil { throw ToolError("'frontmatter_value' needs 'frontmatter_key'.") }
        let paging = try Paging(arguments, configuration: config)
        if !folder.isEmpty && access.isHidden(folder, isDirectory: true) {
            throw ToolError("Folder not found: \(folder)")
        }

        let entries: [JSONValue]
        if tag != nil || key != nil {
            let filter = NoteFilter(folder: folder, recursive: recursive, tag: tag, key: key, value: value)
            entries = try await filteredNotes(config, access, filter)
        } else {
            entries = try await folderEntries(config, access, folder: folder, recursive: recursive)
        }
        let (page, next) = paging.slice(entries)
        return pageResult(page, next: next, extra: ["folder": .string(folder)])
    }
}

/// Notes from the index that match the filters (locked notes cannot match: they are not indexed).
private struct NoteFilter {
    var folder: String
    var recursive: Bool
    var tag: String?
    var key: String?
    var value: String?
}

private func filteredNotes(_ config: Config, _ access: Access, _ filter: NoteFilter) async throws -> [JSONValue] {
    let (folder, recursive, key, value) = (filter.folder, filter.recursive, filter.key, filter.value)
    var notes: [IndexedNote]
    if let tag = filter.tag {
        notes = try await config.index.notes(taggedWith: tag)
        if !folder.isEmpty { notes = notes.filter { NoteAccess.isInFolder($0.path, folder) } }
    } else {
        notes = try await config.index.notes(inFolder: folder.isEmpty ? nil : folder)
    }
    notes = notes.filter { note in
        guard access.canReveal(note.path) else { return false }
        if !recursive {
            let parent = NoteAccess.key(VaultPath.parent(of: note.path))
            guard parent == NoteAccess.key(folder) else { return false }
        }
        if let key { return frontmatterMatches(note.frontmatterJSON, key: key, value: value) }
        return true
    }
    return notes.map(noteEntry)
}

private func noteEntry(_ note: IndexedNote) -> JSONValue {
    [
        "type": "note", "path": .string(note.path), "name": .string(VaultPath.name(of: note.path)),
        "title": .string(note.title), "modified": .string(note.modified.isoString), "size": .int(note.size),
    ]
}

private func frontmatterMatches(_ json: String?, key: String, value: String?) -> Bool {
    guard let json, let object = JSONValue.parse(Data(json.utf8))?.objectValue, let found = object[key] else {
        return false
    }
    guard let value else { return true }
    func matches(_ candidate: JSONValue) -> Bool {
        switch candidate {
        case .string(let text): text == value
        case .int(let number): String(number) == value
        case .double(let number): "\(number)" == value
        case .bool(let flag): "\(flag)" == value
        case .array(let items): items.contains(where: matches)
        default: false
        }
    }
    return matches(found)
}

/// The tree of the vault: subfolders, notes (titles from the index) and locked notes by name.
private func folderEntries(
    _ config: NoteToolsConfiguration, _ access: NoteAccess, folder: String, recursive: Bool
) async throws -> [JSONValue] {
    let tree = try config.vault.scan(subtree: folder)
    guard let root = tree.root else { throw ToolError("Folder not found: \(folder)") }
    var titles: [String: IndexedNote] = [:]
    for note in try await config.index.notes(inFolder: folder.isEmpty ? nil : folder) {
        titles[VaultPath.normalized(note.path)] = note
    }
    var entries: [JSONValue] = []
    func visit(_ node: VaultNode) {
        for child in node.children {
            guard access.canList(child.path) else { continue }
            switch child.kind {
            case .directory:
                if recursive {
                    visit(child)
                } else {
                    entries.append(["type": "folder", "path": .string(child.path), "name": .string(child.name)])
                }
            case .file:
                if NoteAccess.isLocked(child.path) {
                    if child.name.lowercased().hasSuffix(".md.n62lock") {
                        entries.append(["type": "locked", "path": .string(child.path), "name": .string(child.name)])
                    }
                } else if child.isNote {
                    var entry: [String: JSONValue] = [
                        "type": "note", "path": .string(child.path), "name": .string(child.name),
                        "size": .int(Int(child.size)),
                    ]
                    if let modified = child.modified { entry["modified"] = .string(modified.isoString) }
                    if let note = titles[VaultPath.normalized(child.path)] { entry["title"] = .string(note.title) }
                    entries.append(.object(entry))
                }
            }
        }
    }
    visit(root)
    return entries
}
