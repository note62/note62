import Foundation
import VaultKit

#if canImport(CryptoKit)
import CryptoKit
#endif

// The write tools of part 3 of #681 (docs/08): a whole note written only when it is still the one that was read
// (`write_note`), text put at a place of a note (`insert_into_note`), and the properties of the frontmatter changed
// without touching the rest of the file (`set_properties`). `get_outline` (read-only) is in `NoteTools+Files.swift`.
//
// | Tool | Does |
// | --- | --- |
// | `write_note` | replaces the whole text of a note; needs the `version` of `read_note`, refuses when it changed |
// | `insert_into_note` | text at the start, under a heading, at the end of a section or before a line |
// | `set_properties` | sets or removes keys of the frontmatter, the other keys stay as they are |

/// The version of a note: the SHA-256 of its text with `\n` line endings, as hex (a note that was only given other line
/// endings has another version; the BOM is not part of the text). Without CryptoKit (Linux) a 64-bit FNV-1a hash
/// with the length is used, which is enough to tell that a note changed.
func noteVersion(of text: String) -> String {
    let bytes = Data(NoteText.normalized(text).utf8)
    #if canImport(CryptoKit)
    return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    #else
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in bytes {
        hash ^= UInt64(byte)
        hash = hash &* 0x100_0000_01b3
    }
    return String(hash, radix: 16) + "-" + String(bytes.count)
    #endif
}

private let versionProperty: JSONValue = [
    "type": "string",
    "description":
        "The 'version' that read_note or get_outline gave. The change is made only when the note still has it.",
]

/// Refuses a change when the note is not the version the caller read; nothing is written then.
private func requireVersion(_ expected: String?, of current: String) throws {
    guard let expected else { return }
    if noteVersion(of: current) == expected { return }
    throw WriteConflict(
        message:
            "The note has changed since you read it (the version is not \(expected) any more). Nothing was "
            + "overwritten: read the note again with read_note and repeat the change.")
}

// MARK: - write_note

func writeNoteTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "write_note", title: "Write a whole note",
        description:
            "Replaces the whole text of an existing note (frontmatter included) with 'content', but only when the "
            + "note still has the 'version' you got from read_note: when somebody changed it meanwhile the call "
            + "fails and nothing is overwritten (read it again and repeat). The earlier text stays in the version "
            + "history. Prefer edit_note, insert_into_note or set_properties for a part of a note, and create_note "
            + "for a new note.",
        inputSchema: objectSchema(
            [
                "path": pathProperty,
                "content": ["type": "string", "description": "The new text of the whole note.", "minLength": 1],
                "version": versionProperty,
            ], required: ["path", "content", "version"]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "write_note", arguments) {
            try arguments.requireOnly(["path", "content", "version"])
            let path = try writer.policy.notePath(try arguments.requiredString("path"))
            guard
                let content = try textArgument(
                    arguments, "content", writer, limit: writer.configuration.notes.maxFileBytes),
                !content.isEmpty
            else {
                throw ToolError("'content' must not be empty. Use archive_note or delete_note to get rid of a note.")
            }
            let version = try arguments.requiredString("version")
            return try await writer.modify(tool: "write_note", path: path) { current in
                try requireVersion(version, of: current)
                let ending = NoteText.dominantLineEnding(of: current)
                var text = withEnding(content, ending)
                if !text.hasSuffix(ending) { text += ending }
                return NoteChange(text: text, summary: "replaced the whole note (\(text.utf8.count) bytes)")
            }
        }
    }
}

// MARK: - insert_into_note

func insertIntoNoteTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "insert_into_note", title: "Insert text into a note",
        description:
            "Puts text at an exact place of a note ('where'): 'start' (after the frontmatter, before the first "
            + "line of the text), 'after_heading' (on the line right below the heading, before the text of its "
            + "section), 'end_of_section' (after the last line with text of the section of the heading, before "
            + "the next heading; like append_to_note with a heading) or 'line' (before that 1-based line; one "
            + "past the last line appends). get_outline gives the headings and lines. The text gets its own "
            + "line(s). Give 'version' to refuse the change when the note changed since you read it.",
        inputSchema: objectSchema(
            [
                "path": pathProperty,
                "text": ["type": "string", "description": "The Markdown to insert.", "minLength": 1],
                "where": [
                    "type": "string", "enum": ["start", "after_heading", "end_of_section", "line"],
                    "description": "The place of the text.",
                ],
                "heading": [
                    "type": "string",
                    "description": "For 'after_heading' and 'end_of_section': the text of the heading.",
                ],
                "line": [
                    "type": "integer", "minimum": 1, "description": "For 'line': insert before this 1-based line.",
                ],
                "version": versionProperty,
            ], required: ["path", "text", "where"]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "insert_into_note", arguments) {
            try arguments.requireOnly(["path", "text", "where", "heading", "line", "version"])
            let path = try writer.policy.notePath(try arguments.requiredString("path"))
            guard let text = try textArgument(arguments, "text", writer), !text.isEmpty else {
                throw ToolError("Argument 'text' is required.")
            }
            let place = try InsertPlace(
                try arguments.requiredString("where"), heading: try arguments.string("heading"),
                line: try arguments.int("line", in: 1...Int.max))
            let version = try arguments.string("version")
            return try await writer.modify(tool: "insert_into_note", path: path) { current in
                try requireVersion(version, of: current)
                return try inserted(text, into: current, at: place)
            }
        }
    }
}

/// Where `insert_into_note` puts the text.
enum InsertPlace {
    case start
    case afterHeading(String)
    case endOfSection(String)
    case line(Int)

    init(_ name: String, heading: String?, line: Int?) throws {
        func needHeading() throws -> String {
            guard let heading, !heading.isEmpty else { throw ToolError("'where' \(name) needs 'heading'.") }
            return heading
        }
        switch name {
        case "start":
            self = .start
        case "after_heading":
            self = .afterHeading(try needHeading())
        case "end_of_section":
            self = .endOfSection(try needHeading())
        case "line":
            guard let line else { throw ToolError("'where' line needs 'line'.") }
            self = .line(line)
        default:
            throw ToolError("Unknown 'where': use start, after_heading, end_of_section or line.")
        }
        if heading != nil, case .start = self { throw ToolError("'heading' is for after_heading and end_of_section.") }
        if heading != nil, case .line = self { throw ToolError("'heading' is for after_heading and end_of_section.") }
        if line != nil, name != "line" { throw ToolError("'line' is only for 'where' line.") }
    }
}

func inserted(_ text: String, into current: String, at place: InsertPlace) throws -> NoteChange {
    let ending = NoteText.dominantLineEnding(of: current)
    var addition = withEnding(text, ending)
    if !addition.hasSuffix(ending) { addition += ending }
    let lines = linesWithEndings(current)
    let plain = lines.map(\.text)
    let body = frontmatterEnd(of: plain)
    let insertAt: Int
    let placeText: String
    switch place {
    case .start:
        insertAt = min(body, lines.count)
        placeText = "at the start"
    case .afterHeading(let heading):
        guard let found = section(of: plain, heading: heading) else { throw ToolError("Heading not found: \(heading)") }
        insertAt = found.bodyStart
        placeText = "below the heading"
    case .endOfSection(let heading):
        guard let found = section(of: plain, heading: heading) else { throw ToolError("Heading not found: \(heading)") }
        var at = found.end
        while at > found.bodyStart, plain[at - 1].allSatisfy({ $0 == " " || $0 == "\t" }) { at -= 1 }
        insertAt = at
        placeText = "at the end of a section"
    case .line(let number):
        guard number <= lines.count + 1 else {
            throw ToolError("'line' is beyond the end of the note (\(lines.count) lines; \(lines.count + 1) appends).")
        }
        guard number - 1 >= body else {
            throw ToolError("Line \(number) is inside the frontmatter (it ends on line \(body)). Use set_properties.")
        }
        insertAt = number - 1
        placeText = "before line \(number)"
    }
    let result = spliced(addition, atLine: insertAt, into: lines, ending: ending)
    return NoteChange(text: result, summary: "inserted \(addition.utf8.count) bytes \(placeText)")
}

// MARK: - set_properties

func setPropertiesTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "set_properties", title: "Set the properties of a note",
        description:
            "Sets or removes properties (keys) of the frontmatter of a note without rewriting the rest of the file: "
            + "the other keys keep their order and their form. 'set' is an object of key to value (text, number, "
            + "true/false, null, or a list of those, which is written as a YAML list, e.g. tags); a key that is not "
            + "there is added at the end of the frontmatter, and a note without frontmatter gets one. 'remove' is "
            + "a list of keys to delete. Nested objects are not supported (use edit_note). Give 'version' to "
            + "refuse the change when the note changed since you read it.",
        inputSchema: objectSchema(
            [
                "path": pathProperty,
                "set": ["type": "object", "description": "Keys to set, with their values."],
                "remove": ["type": "array", "items": ["type": "string"], "description": "Keys to remove."],
                "version": versionProperty,
            ], required: ["path"]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "set_properties", arguments) {
            try arguments.requireOnly(["path", "set", "remove", "version"])
            let path = try writer.policy.notePath(try arguments.requiredString("path"))
            let givenSet = arguments.values["set"]
            let setValues = givenSet?.objectValue ?? [:]
            let isObjectOrAbsent = givenSet == nil || givenSet == .null || givenSet?.objectValue != nil
            guard isObjectOrAbsent else { throw ToolError("Argument 'set' must be an object.") }
            let removed = try arguments.stringArray("remove") ?? []
            guard !setValues.isEmpty || !removed.isEmpty else { throw ToolError("Give 'set' or 'remove'.") }
            let sorted = try setValues.keys.sorted().map { key in
                (key, try propertyLines(key: key, value: setValues[key] ?? .null))
            }
            if let both = removed.first(where: { setValues[$0] != nil }) {
                throw ToolError("The key '\(both)' is both in 'set' and in 'remove'.")
            }
            let version = try arguments.string("version")
            return try await writer.modify(tool: "set_properties", path: path) { current in
                try requireVersion(version, of: current)
                return try settingProperties(in: current, set: sorted, remove: removed)
            }
        }
    }
}

/// The lines (without line endings) of `key: value` for the frontmatter.
func propertyLines(key: String, value: JSONValue) throws -> [String] {
    guard !key.isEmpty, !key.contains("\n"), !key.contains("\r") else {
        throw ToolError("A property key is empty or has a line break.")
    }
    let name = yamlScalar(key, forKey: true)
    switch value {
    case .array(let items):
        if items.isEmpty { return ["\(name): []"] }
        return ["\(name):"] + (try items.map { "  - " + (try yamlValue($0)) })
    case .object:
        throw ToolError("The value of '\(key)' is an object: nested values are not supported.")
    default:
        let text = try yamlValue(value)
        return [text.isEmpty ? "\(name):" : "\(name): \(text)"]
    }
}

private func yamlValue(_ value: JSONValue) throws -> String {
    switch value {
    case .null: return ""
    case .bool(let flag): return flag ? "true" : "false"
    case .int(let number): return String(number)
    case .double(let number): return String(number)
    case .string(let text):
        guard !text.contains("\n"), !text.contains("\r") else {
            throw ToolError("A value with a line break is not supported.")
        }
        return yamlScalar(text, forKey: false)
    default: throw ToolError("A list may only hold text, numbers and true/false.")
    }
}

/// A string as a YAML scalar: plain when that reads back as the same text, double-quoted otherwise.
private func yamlScalar(_ text: String, forKey: Bool) -> String {
    let reserved: Set<String> = ["true", "false", "yes", "no", "on", "off", "null", "~", "y", "n"]
    let plain =
        !text.isEmpty && text == text.trimmingCharacters(in: .whitespaces) && !reserved.contains(text.lowercased())
        && (text.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil
            || text.range(of: #"^[\p{L}_][\p{L}\p{N} _./()@+-]*$"#, options: .regularExpression) != nil)
        && !text.contains(" #")
    if plain { return text }
    var quoted = "\""
    for scalar in text.unicodeScalars {
        switch scalar {
        case "\"": quoted += "\\\""
        case "\\": quoted += "\\\\"
        case "\t": quoted += "\\t"
        default:
            // Control characters (also U+007F–U+009F), line and paragraph separators and the BOM are not allowed raw.
            let forbidden =
                scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value) || scalar.value == 0x2028
                || scalar.value == 0x2029 || scalar.value == 0xFEFF
            quoted += forbidden ? String(format: "\\u%04X", scalar.value) : String(scalar)
        }
    }
    return quoted + "\""
}

/// The key of a top-level line of the frontmatter (`key: value`, `"key": value`), or nil for a line that continues a
/// value, a comment or a blank line.
private func topLevelKey(_ line: Substring) -> String? {
    guard let first = line.first, first != " ", first != "\t", first != "#", first != "-" || !line.hasPrefix("- ")
    else {
        return nil
    }
    if first == "\"" || first == "'" {
        guard let quoted = quotedKey(line, quote: first) else { return nil }
        let after = quoted.rest.drop(while: { $0 == " " })
        return after.first == ":" ? quoted.key : nil
    }
    // The separator is the first colon followed by a blank or the end of the line (`source:url: x` has key `source:url`).
    var search = line.startIndex
    while let colon = line[search...].firstIndex(of: ":") {
        let after = line[line.index(after: colon)...]
        if after.isEmpty || after.first == " " || after.first == "\t" {
            return line[..<colon].trimmingCharacters(in: .whitespaces)
        }
        search = line.index(after: colon)
    }
    return nil
}

/// The decoded text of a quoted key at the start of `line` and what follows its closing quote: YAML escapes in a
/// double-quoted key (`\"`, `\\`, `\t`, `\uXXXX` …), `''` in a single-quoted one.
private func quotedKey(_ line: Substring, quote: Character) -> (key: String, rest: Substring)? {
    var key = ""
    var index = line.index(after: line.startIndex)
    while index < line.endIndex {
        let character = line[index]
        index = line.index(after: index)
        if character == quote {
            if quote == "'", index < line.endIndex, line[index] == "'" {
                key.append("'")
                index = line.index(after: index)
                continue
            }
            return (key, line[index...])
        }
        guard character == "\\", quote == "\"" else {
            key.append(character)
            continue
        }
        guard index < line.endIndex else { return nil }
        let escaped = line[index]
        index = line.index(after: index)
        switch escaped {
        case "t": key.append("\t")
        case "n": key.append("\n")
        case "r": key.append("\r")
        case "0": key.append("\0")
        case "u", "x", "U":
            let length = escaped == "u" ? 4 : (escaped == "x" ? 2 : 8)
            guard let end = line.index(index, offsetBy: length, limitedBy: line.endIndex),
                let value = UInt32(line[index..<end], radix: 16), let scalar = Unicode.Scalar(value)
            else { return nil }
            key.unicodeScalars.append(scalar)
            index = end
        default: key.append(escaped)
        }
    }
    return nil
}

// swiftlint:disable cyclomatic_complexity function_body_length
/// Whether a YAML anchor (`&a`) or alias (`*a`) starts a node anywhere in the frontmatter lines. It follows the YAML
/// tokens instead of searching the text: a `*` or `&` inside a quoted string, a comment, a block scalar or a plain
/// word (`a*b`) is not one. A node starts at the beginning of a value, after a sequence dash or a mapping key, and
/// after `[`, `{`, `,` or `:` in a flow collection.
func frontmatterUsesAnchors(_ lines: [Substring]) -> Bool {
    func isNameStart(_ character: Character?) -> Bool {
        guard let character else { return false }
        return character.isLetter || character.isNumber || character == "_" || character == "-"
    }
    var flowDepth = 0
    var quote: Character?  // the quote of a string that continues from the previous line
    var blockParentIndent: Int?  // the indent of the line that opened a block scalar
    var expectNode = true
    var nodeIndent = 0  // the indent of the line where the current block node started
    var afterQuote = false  // the previous token was a quoted string
    var entryColumn: Int?  // the column where the first node of the line started, after any dashes
    for line in lines {
        let chars = Array(line)
        let indent = chars.prefix(while: { $0 == " " || $0 == "\t" }).count
        if let parent = blockParentIndent {
            if indent == chars.count || indent > parent { continue }
            blockParentIndent = nil
        }
        entryColumn = nil
        if quote == nil, flowDepth == 0 {
            // An indented line after a plain value continues it; its first characters are text, not a node start.
            if expectNode || indent <= nodeIndent {
                expectNode = true
                nodeIndent = indent
            }
        }
        var index = 0
        while index < chars.count {
            let character = chars[index]
            let next: Character? = index + 1 < chars.count ? chars[index + 1] : nil
            let previousIsSpace = index == 0 || chars[index - 1] == " " || chars[index - 1] == "\t"
            index += 1
            if let open = quote {
                if open == "\"", character == "\\" {
                    index += 1
                } else if character == open {
                    if open == "'", next == "'" {
                        index += 1
                    } else {
                        quote = nil
                        afterQuote = true
                    }
                }
                continue
            }
            if character == " " || character == "\t" { continue }
            let wasQuoted = afterQuote
            afterQuote = false
            if character == "#", previousIsSpace { break }
            let endsIndicator = next == nil || next == " " || next == "\t"
            if expectNode {
                let isIndicator = (character == "-" || character == "?") && endsIndicator
                if flowDepth == 0, entryColumn == nil, !isIndicator { entryColumn = index - 1 }
                switch character {
                case "&", "*":
                    if isNameStart(next) { return true }
                    expectNode = false
                case "\"", "'":
                    quote = character
                    expectNode = false
                case "|", ">":
                    if flowDepth == 0 {
                        blockParentIndent = entryColumn == index - 1 ? indent : (entryColumn ?? indent)
                        index = chars.count
                    } else {
                        expectNode = false
                    }
                case "[", "{": flowDepth += 1
                case "!":
                    while index < chars.count, !" \t,[]{}".contains(chars[index]) { index += 1 }
                case "-":
                    if !(endsIndicator && flowDepth == 0) { expectNode = false }
                case "?":
                    if !endsIndicator { expectNode = false }
                case ",": break
                case "]", "}":
                    flowDepth = max(0, flowDepth - 1)
                    expectNode = false
                case ":":
                    if !endsIndicator { expectNode = false }
                default: expectNode = false
                }
            } else if flowDepth > 0 {
                switch character {
                case ",": expectNode = true
                case "]", "}": flowDepth = max(0, flowDepth - 1)
                case ":":
                    if wasQuoted || endsIndicator || next == "," || next == "]" || next == "}" { expectNode = true }
                default: break
                }
            } else if character == ":", endsIndicator {
                expectNode = true
            }
        }
    }
    return false
}
// swiftlint:enable cyclomatic_complexity function_body_length

/// A frontmatter this tool does not edit line by line: an indented mapping, or anchors and aliases (`&a`, `*a`), which
/// a replaced line could leave dangling.
private func refuseUnsupportedFrontmatter(_ lines: [Substring], closing: Int) throws {
    var hasTopLevelKey = false
    var hasIndentedContent = false
    if frontmatterUsesAnchors(Array(lines[1..<closing])) {
        throw ToolError("The frontmatter uses YAML anchors or aliases; edit it with edit_note instead.")
    }
    for number in 1..<closing {
        let line = lines[number]
        if let first = line.first, first == "{" || first == "[" {
            throw ToolError("The frontmatter is a flow mapping; edit it with edit_note instead.")
        }
        if topLevelKey(line) != nil { hasTopLevelKey = true }
        let body = line.drop(while: { $0 == " " || $0 == "\t" })
        if body.count < line.count, !body.isEmpty, !body.hasPrefix("#") { hasIndentedContent = true }
    }
    // Indented lines under a key are its value; a mapping that is indented as a whole has no top-level key at all.
    if hasIndentedContent, !hasTopLevelKey {
        throw ToolError("The frontmatter is indented; edit it with edit_note instead.")
    }
}

func settingProperties(
    in current: String, set: [(String, [String])], remove: [String]
) throws -> NoteChange {
    let ending = NoteText.dominantLineEnding(of: current)
    var lines = linesWithEndings(current)
    let plain = lines.map(\.text)
    let end = frontmatterEnd(of: plain)
    if end == 0 {
        // No frontmatter: a new one is made when something is to be set.
        guard !set.isEmpty else { return NoteChange(text: current, summary: "nothing to remove") }
        var block = "---" + ending
        for (_, entry) in set { for line in entry { block += line + ending } }
        block += "---" + ending
        let summary = "added a frontmatter with \(set.count) propert\(set.count == 1 ? "y" : "ies")"
        return NoteChange(text: block + current, summary: summary)
    }
    try refuseUnsupportedFrontmatter(plain, closing: end - 1)
    // The key of each line of the frontmatter between the fences, and where each key's lines end.
    func closingLine() -> Int { frontmatterEnd(of: lines.map(\.text)) - 1 }
    func ranges() -> [PropertyRange] {
        var found: [PropertyRange] = []
        let closing = closingLine()
        for number in 1..<closing {
            if let key = topLevelKey(lines[number].text) {
                if !found.isEmpty { found[found.count - 1].end = number }
                found.append(PropertyRange(key: key, start: number, end: closing))
            }
        }
        return found
    }
    var changed: [String] = []
    for key in remove {
        guard let range = ranges().first(where: { $0.key == key }) else { continue }
        lines.removeSubrange(range.start..<range.end)
        changed.append("removed \(key)")
    }
    for (key, entry) in set {
        let newLines = entry.map { (text: Substring($0), ending: Substring(ending)) }
        if let range = ranges().first(where: { $0.key == key }) {
            let old = lines[range.start..<range.end].map { String($0.text) }
            if old == entry { continue }
            lines.replaceSubrange(range.start..<range.end, with: newLines)
        } else {
            lines.insert(contentsOf: newLines, at: closingLine())
        }
        changed.append("set \(key)")
    }
    guard !changed.isEmpty else { return NoteChange(text: current, summary: "no property changed") }
    let text = lines.reduce(into: "") { $0 += $1.text + $1.ending }
    return NoteChange(text: text, summary: changed.joined(separator: ", "))
}

/// The lines of one top-level key of a frontmatter: from its line to where the next key (or the closing fence) starts.
private struct PropertyRange {
    var key: String
    var start: Int
    var end: Int
}
