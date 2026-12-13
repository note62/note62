import Foundation
import MarkdownKit

/// The type of a property of the frontmatter, as the Properties tab of the right panel shows and edits it.
public enum PropertyValue: Hashable, Sendable {
    case text(String)
    /// A number as written (`3`, `2.5`).
    case number(String)
    /// A date without a time, `2026-12-10`.
    case date(String)
    /// A date with a time, as written (`2026-12-10T09:30:00Z`).
    case dateTime(String)
    case bool(Bool)
    case list([String])
    /// The `tags` property: names without `#`.
    case tags([String])
    /// A link: `[[Note]]`, a Markdown link or an address.
    case link(String)
    /// Something the panel does not edit (a nested map or a list of maps), shown as text.
    case unsupported(String)

    public var isEditable: Bool {
        if case .unsupported = self { return false }
        return true
    }
}

/// One key of the frontmatter with its typed value.
public struct Property: Identifiable, Hashable, Sendable {
    public var key: String
    public var value: PropertyValue
    public var id: String { key }
}

/// What the note has in front of its text.
public enum PropertiesState: Equatable, Sendable {
    /// No frontmatter.
    case none
    /// The YAML cannot be read: the panel shows the message and leaves the text alone.
    case invalid(message: String, line: Int)
    case properties([Property])
    /// The properties are shown but cannot be changed without damaging the text (a flow mapping such as
    /// `{a: 1, b: 2}` as the frontmatter): the panel disables the fields and says so.
    case readOnly([Property])

    public var properties: [Property] {
        switch self {
        case .properties(let list), .readOnly(let list): list
        default: []
        }
    }

    public var isReadOnly: Bool {
        if case .readOnly = self { return true }
        return false
    }
}

/// Reading and changing the frontmatter of a note as text (docs/09, docs/02). Every change takes the text of the
/// note and returns the new text: it is applied as an edit of the open editor (`OpenNote.editProperties`), never
/// written to the disk on its own. Lines of other properties, their order and comments stay as they are; only the
/// lines of the changed property are written again (a list becomes a flow list `[a, b]`).
public enum FrontmatterEditing {
    // MARK: Reading

    public static func state(of text: String) -> PropertiesState {
        guard let frontmatter = MarkdownDocument(text).frontmatter else { return .none }
        if let error = frontmatter.error { return .invalid(message: error.message, line: error.line + 1) }
        let list = frontmatter.entries.map { Property(key: $0.key, value: value(of: $0)) }
        return Layout(text).isSafeToEdit ? .properties(list) : .readOnly(list)
    }

    static func value(of entry: FrontmatterEntry) -> PropertyValue {
        let isTags = entry.key.lowercased() == "tags" || entry.key.lowercased() == "tag"
        switch entry.value {
        case .null:
            return isTags ? .tags([]) : .text("")
        case .string(let text):
            if isTags { return .tags(tagNames(text)) }
            return isLink(text) ? .link(text) : .text(text)
        case .integer, .double:
            return .number(entry.value.scalarText ?? "")
        case .bool(let flag):
            return .bool(flag)
        case .date(_, let source):
            return source.count == 10 ? .date(source) : .dateTime(source)
        case .list(let items):
            let texts = items.compactMap(\.scalarText)
            guard texts.count == items.count else { return .unsupported(describe(entry.value)) }
            if isTags { return .tags(texts.flatMap(tagNames)) }
            // A list of numbers or booleans would come back as strings when edited: it is shown, not edited.
            let allStrings = items.allSatisfy { if case .string = $0 { true } else { false } }
            return allStrings ? .list(texts) : .unsupported(describe(entry.value))
        case .map:
            return .unsupported(describe(entry.value))
        }
    }

    private static func tagNames(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map { word in
            word.hasPrefix("#") ? String(word.dropFirst()) : String(word)
        }.filter { !$0.isEmpty }
    }

    static func isLink(_ text: String) -> Bool {
        let value = text.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("[[") && value.hasSuffix("]]") { return true }
        return value.hasPrefix("http://") || value.hasPrefix("https://")
    }

    private static func describe(_ value: FrontmatterValue) -> String {
        switch value {
        case .null: return ""
        case .list(let items): return items.map(describe).joined(separator: ", ")
        case .map(let map):
            return map.keys.sorted().map { "\($0): \(describe(map[$0] ?? .null))" }.joined(separator: ", ")
        default: return value.scalarText ?? ""
        }
    }

    // MARK: Changing

    /// The note with the property `key` set to `value`; a new property goes to the end of the frontmatter, and a
    /// note without a frontmatter gets one. `nil` when the frontmatter is not valid YAML (it is not touched) or the
    /// key cannot be written.
    public static func setting(_ value: PropertyValue, for key: String, in text: String) -> String? {
        guard isValidKey(key), case let layout = Layout(text), !layout.isInvalid, layout.isSafeToEdit else {
            return nil
        }
        switch value {
        case .dateTime(let stamp) where !isTimestamp(stamp): return nil
        case .date(let day) where !isTimestamp(day): return nil
        default: break
        }
        var lines = layout.lines
        var new = yamlLines(key: key, value: value).map { $0 + layout.terminator }
        if let range = layout.span(ofKey: key) {
            // A comment at the end of the property's first line belongs to the file, not to the old value.
            if let comment = trailingComment(of: lines[range.lowerBound]), !new.isEmpty {
                new[0] = String(new[0].dropLast(layout.terminator.count)) + comment + layout.terminator
            }
            lines.replaceSubrange(range, with: new)
        } else if let closing = layout.closing {
            lines.insert(contentsOf: new, at: closing)
        } else {
            let fence = "---" + layout.terminator
            lines.insert(contentsOf: [fence] + new + [fence], at: 0)
        }
        return verified(lines.joined(), against: layout, changing: key)
    }

    /// The comment that ends `line` (the blank before the `#` included, the line terminator not), or nil. A `#`
    /// only starts a comment after white space and outside quotes; a quote only opens at the start of a token.
    static func trailingComment(of line: String) -> String? {
        var quote: Character?
        var previous: Character = " "
        var escaped = false
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if let open = quote {
                if escaped {
                    escaped = false
                } else if character == "\\" && open == "\"" {
                    escaped = true
                } else if character == open {
                    quote = nil
                }
            } else if character == "\"" || character == "'", " :[{,".contains(previous) {
                quote = character
            } else if character == "#", previous == " " || previous == "\t" {
                var start = index
                while start > line.startIndex, " \t".contains(line[line.index(before: start)]) {
                    start = line.index(before: start)
                }
                let comment = line[start...].trimmingCharacters(in: .newlines)
                return start == line.startIndex ? nil : comment
            }
            previous = character
            index = line.index(after: index)
        }
        return nil
    }

    /// The note without the property `key`; the last property takes the whole frontmatter with it (when nothing
    /// else, like a comment, is in it).
    public static func removing(_ key: String, from text: String) -> String? {
        let layout = Layout(text)
        guard !layout.isInvalid, layout.isSafeToEdit, let range = layout.span(ofKey: key),
            let closing = layout.closing
        else { return nil }
        var lines = layout.lines
        let others = (1..<closing).filter { !range.contains($0) }
        let onlyBlankLinesAround = others.allSatisfy {
            lines[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if layout.entries.count == 1, onlyBlankLinesAround {
            lines.removeSubrange(0...closing)
        } else {
            lines.removeSubrange(range)
        }
        return verified(lines.joined(), against: layout, changing: key)
    }

    /// The edited text when every other property still reads the same, else nil: a change that would damage
    /// something it was not meant to touch is refused instead of written.
    private static func verified(_ edited: String, against layout: Layout, changing key: String) -> String? {
        guard let frontmatter = MarkdownDocument(edited).frontmatter else { return edited }
        guard frontmatter.error == nil else { return nil }
        let before = layout.entries.filter { $0.key != key }
        let after = frontmatter.entries.filter { $0.key != key }
        guard before.count == after.count,
            zip(before, after).allSatisfy({ $0.key == $1.key && identical($0.value, $1.value) })
        else { return nil }
        return edited
    }

    /// Equal values, where `NaN` (`.nan` in YAML) equals itself: `==` would make every edit of such a note fail.
    private static func identical(_ left: FrontmatterValue, _ right: FrontmatterValue) -> Bool {
        switch (left, right) {
        case (.double(let a), .double(let b)): a.bitPattern == b.bitPattern
        case (.list(let a), .list(let b)): a.count == b.count && zip(a, b).allSatisfy { identical($0, $1) }
        case (.map(let a), .map(let b)):
            a.count == b.count && a.allSatisfy { key, value in b[key].map { identical(value, $0) } ?? false }
        default: left == right
        }
    }

    /// A key that can be written as a plain YAML key.
    public static func isValidKey(_ key: String) -> Bool {
        guard key == key.trimmingCharacters(in: .whitespaces), !key.isEmpty else { return false }
        let forbidden = CharacterSet(charactersIn: ":#[]{}&*!|>'\"%@`,?-").union(.controlCharacters)
        if key.unicodeScalars.first.map({ forbidden.contains($0) }) == true { return false }
        return key.unicodeScalars.allSatisfy { !$0.properties.isWhitespace || $0 == " " }
            && !key.contains(":") && !key.contains("#")
    }

    // MARK: Layout

    /// The lines of a note (with their terminators) and where the frontmatter is in them.
    struct Layout {
        var lines: [String] = []
        var terminator = "\n"
        /// The index of the closing `---` line; nil without a frontmatter.
        var closing: Int?
        var entries: [FrontmatterEntry] = []
        var isInvalid = false
        /// False for a structure that cannot be rewritten line by line: a flow mapping as the document, a complex
        /// key (`? key`), or several keys on one line.
        var isSafeToEdit = true

        init(_ text: String) {
            terminator = text.contains("\r\n") ? "\r\n" : "\n"
            lines = Self.split(text)
            guard let frontmatter = MarkdownDocument(text).frontmatter else { return }
            if frontmatter.error != nil {
                isInvalid = true
                return
            }
            let yamlLines = frontmatter.yaml.isEmpty ? 0 : Self.split(frontmatter.yaml).count
            closing = frontmatter.yamlStartLine + yamlLines
            entries = frontmatter.entries
            let yamlEnd = min(frontmatter.yamlStartLine + yamlLines, lines.count)
            let first = lines[frontmatter.yamlStartLine..<yamlEnd].first(where: Self.isContentLine)
            let isFlow = first?.trimmingCharacters(in: .whitespaces).hasPrefix("{") == true
            let lineNumbers = entries.map(\.line)
            let hasComplexKey = lines[frontmatter.yamlStartLine..<yamlEnd].contains {
                $0.hasPrefix("?") && ($0.dropFirst().first.map { $0 == " " || $0 == "\t" || $0.isNewline } ?? true)
            }
            isSafeToEdit = !isFlow && !hasComplexKey && Set(lineNumbers).count == lineNumbers.count
        }

        /// The lines of the property: from its key to the end of its value. Comments and blank lines after the
        /// value stay out of the range (they belong to the file, not to the value); a block scalar (`|`, `>`)
        /// keeps all its indented lines, a `#` among them is text.
        func span(ofKey key: String) -> Range<Int>? {
            guard let index = entries.lastIndex(where: { $0.key == key }), let closing else { return nil }
            let start = entries[index].line
            let limit = min(index + 1 < entries.count ? entries[index + 1].line : closing, lines.count)
            // The header of a block scalar follows the key, after an optional tag and anchor (`!!str |`, `&a >`).
            let afterKey = lines[start].drop { $0 != ":" }.dropFirst()
            let header =
                afterKey.split(separator: " ", omittingEmptySubsequences: true)
                .drop { $0.hasPrefix("!") || $0.hasPrefix("&") }.first.map(String.init) ?? ""
            let isBlockScalar = header.hasPrefix("|") || header.hasPrefix(">")
            var end = start + 1
            var line = start + 1
            while line < limit {
                let text = lines[line].trimmingCharacters(in: .whitespacesAndNewlines)
                let indented = lines[line].first.map { $0 == " " || $0 == "\t" } ?? false
                if !text.isEmpty, !text.hasPrefix("#") || (isBlockScalar && indented) { end = line + 1 }
                line += 1
            }
            return start..<end
        }

        private static func isContentLine(_ line: String) -> Bool {
            let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
            return !text.isEmpty && !text.hasPrefix("#")
        }

        /// Splits after every line terminator (`\n`, `\r\n`), keeping them.
        static func split(_ text: String) -> [String] {
            var result: [String] = []
            var current = ""
            for character in text {
                current.append(character)
                if character == "\n" || character == "\r\n" {
                    result.append(current)
                    current = ""
                }
            }
            if !current.isEmpty { result.append(current) }
            return result
        }
    }

    // MARK: Writing YAML

    static func yamlLines(key: String, value: PropertyValue) -> [String] {
        switch value {
        case .text(let text): return ["\(key): \(scalar(text, forceString: true))"]
        case .number(let text): return ["\(key): \(isNumber(text) ? text : quoted(text))"]
        case .date(let text), .dateTime(let text): return ["\(key): \(text)"]
        case .bool(let flag): return ["\(key): \(flag ? "true" : "false")"]
        case .link(let text): return ["\(key): \(quoted(text))"]
        case .list(let items):
            return ["\(key): [\(items.map { scalar($0, forceString: true, inFlow: true) }.joined(separator: ", "))]"]
        case .tags(let items):
            return ["\(key): [\(items.map { scalar($0, forceString: true, inFlow: true) }.joined(separator: ", "))]"]
        case .unsupported(let text): return ["\(key): \(quoted(text))"]
        }
    }

    /// How YAML reads `text` written as a plain scalar (alone, or as an item of a flow list).
    private static func plainReading(of text: String, inFlow: Bool = false) -> FrontmatterValue? {
        guard !text.contains(where: \.isNewline) else { return nil }
        let yaml = inFlow ? "k: [\(text)]" : "k: \(text)"
        guard let frontmatter = MarkdownDocument("---\n\(yaml)\n---\n").frontmatter, frontmatter.error == nil,
            frontmatter.entries.count == 1, let value = frontmatter.entries.first?.value
        else { return nil }
        if inFlow {
            guard case .list(let items) = value, items.count == 1 else { return nil }
            return items[0]
        }
        return value
    }

    /// True when YAML reads `text` as a number (`3`, `2.5`, `0b101`, `.inf`), so that it can be written plain.
    public static func isNumber(_ text: String) -> Bool {
        // YAML also reads `1 # c`, `&a 3` and `!!int 3` as numbers: a comment, an anchor or a tag is not a number.
        guard text == text.trimmingCharacters(in: .whitespaces), !text.contains(" #"),
            let first = text.first, !"&!*|>".contains(first)
        else { return false }
        switch plainReading(of: text) {
        case .integer, .double: return true
        default: return false
        }
    }

    /// True when YAML reads `text` as a date or a timestamp exactly as written, so that it can be written plain.
    public static func isTimestamp(_ text: String) -> Bool {
        guard case .date(_, let source) = plainReading(of: text), source == text else { return false }
        // `2026-02-30` is read as a date by the parser, but there is no such day.
        let parts = text.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return true }
        let calendar = Calendar(identifier: .gregorian)
        let day = DateComponents(calendar: calendar, year: parts[0], month: parts[1], day: parts[2])
        return day.isValidDate
    }

    /// A string as a YAML scalar: plain when it reads back as the same string, else in double quotes.
    static func scalar(_ text: String, forceString: Bool, inFlow: Bool = false) -> String {
        needsQuotes(text, inFlow: inFlow) ? quoted(text) : text
    }

    static func quoted(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": result += "\\\\"
            case "\"": result += "\\\""
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            default:
                // Control characters and the Unicode line and paragraph separators would be read as line breaks.
                switch scalar.properties.generalCategory {
                case .control, .lineSeparator, .paragraphSeparator:
                    result += String(format: "\\u%04X", scalar.value)
                default: result.unicodeScalars.append(scalar)
                }
            }
        }
        return result + "\""
    }

    private static func needsQuotes(_ text: String, inFlow: Bool) -> Bool {
        if text.isEmpty || text != text.trimmingCharacters(in: .whitespacesAndNewlines) { return true }
        if let first = text.first, "-?:,[]{}#&*!|>'\"%@`".contains(first) { return true }
        if text.contains(": ") || text.contains(" #") || text.hasSuffix(":") { return true }
        if text.contains("\n") || text.contains("\r") || text.contains("\t") { return true }
        if inFlow, text.contains(where: { ",[]{}".contains($0) }) { return true }
        let lower = text.lowercased()
        if ["true", "false", "yes", "no", "on", "off", "y", "n", "null", "~"].contains(lower) { return true }
        if Double(text) != nil || text.hasPrefix("0x") || text.hasPrefix("0o") { return true }
        if text.range(of: #"^\d{4}-\d{1,2}-\d{1,2}"#, options: .regularExpression) != nil { return true }
        // What YAML would resolve to another type (`0b101`, `.inf`, `1:20`, `1_000`) or fail to read at all.
        guard case .string(let read)? = plainReading(of: text, inFlow: inFlow), read == text else { return true }
        return false
    }
}

extension OpenNote {
    /// Applies a change of the frontmatter as one edit of the editor (it is saved like typing and ⌘Z takes it
    /// back). `false` when the change gave nothing (an invalid frontmatter, the same text).
    @discardableResult
    public func editProperties(_ change: (String) -> String?) -> Bool {
        guard let updated = change(editor.text) else { return false }
        return editor.applyTextChange(to: updated)
    }
}
