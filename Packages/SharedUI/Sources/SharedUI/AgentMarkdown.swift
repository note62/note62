import Foundation

// The answer of the agent as blocks (docs/08, docs/09): paragraphs, headings, bullet and numbered lists (nested), fenced
// code, tables. `AttributedString(markdown:)` with the inline-only syntax shows bold, links and code but leaves the block
// markers (`- `, `1. `) as text, so the panel draws the blocks itself and only the text inside a block goes through
// the inline parser. The parser is tolerant on purpose: an answer streams in piece by piece, so every prefix of an
// answer must give sensible blocks (an open code fence is code, a lone `-` is an empty item).

/// A block of an answer of the agent.
public enum AgentMarkdownBlock: Equatable, Sendable {
    case paragraph(String)
    case heading(level: Int, text: String)
    /// `isClosed` is false for a fence that has not been closed yet (the answer is still streaming).
    case code(language: String?, text: String, isClosed: Bool)
    case list(AgentMarkdownList)
    case table(AgentMarkdownTable)
    case rule
}

/// A table: the header, the alignment of the columns (from the delimiter row) and the rows. Every row has as many
/// cells as the header (a short row, as one still streaming, is padded, a long one is cut). The cells are inline
/// Markdown.
public struct AgentMarkdownTable: Equatable, Sendable {
    public enum Alignment: Equatable, Sendable {
        case leading, center, trailing
    }

    public var alignments: [Alignment]
    public var header: [String]
    public var rows: [[String]]
}

/// A bullet or numbered list; the items may hold nested lists and code.
public struct AgentMarkdownList: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        /// The text of the item (inline Markdown), the lines of a paragraph joined by `\n`.
        public var text: String
        public var children: [AgentMarkdownBlock]
    }

    public var isOrdered: Bool
    /// The number of the first item of a numbered list.
    public var start: Int
    public var items: [Item]
}

public enum AgentMarkdown {
    /// The blocks of an answer (a complete one or the part that has arrived so far).
    public static func blocks(_ text: String) -> [AgentMarkdownBlock] {
        var parser = Parser()
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        parser.run(normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
        return parser.blocks
    }

    /// The inline Markdown of a block (bold, italic, code, links) with its line breaks.
    public static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    // MARK: Parser

    private struct FlatItem {
        var indent: Int
        var isOrdered: Bool
        var number: Int
        /// The bullet character or the delimiter of a number: a list ends when it changes.
        var kind: Character
        var text: String
        /// What follows the text of the item (code, later paragraphs), in the order the agent sent it.
        var children: [Child] = []
    }

    /// A block of an item with its place among the items: it comes after the items before `after` (the nested ones).
    private struct Child {
        var after: Int
        var block: AgentMarkdownBlock
    }

    /// Where the next continuation line goes: to the text of an item, to a paragraph after its code, or (after
    /// code) to a new paragraph.
    private enum Open {
        case none
        case text(Int)
        case child(item: Int, index: Int)
    }

    private struct Marker {
        var indent: Int
        var isOrdered: Bool
        var number: Int
        var kind: Character
        var content: String
        /// The column where the content of the item starts (the indent of what belongs to it).
        var column: Int
    }

    private struct Parser {
        var blocks: [AgentMarkdownBlock] = []
        private var paragraph: [String] = []
        private var items: [FlatItem] = []
        private var blankBefore = false
        private var open = Open.none
        /// Items that are over (a later paragraph of their parent, or a later sibling, came): they take no more blocks.
        private var inactive = Set<Int>()

        mutating func run(_ lines: [String]) {
            var index = 0
            while index < lines.count {
                let line = lines[index]
                index += 1
                if let fence = Self.fence(of: line) ?? openFenceOfItem(line) {
                    var body: [String] = []
                    var closed = false
                    // The code of an item ends where the item does, with no closing fence needed.
                    let edge = activeOwner(forIndent: fence.indent).map { items[$0].indent }
                    while index < lines.count {
                        let next = lines[index]
                        index += 1
                        if let edge, !next.allSatisfy({ $0 == " " || $0 == "\t" }), Self.indent(of: next) <= edge {
                            index -= 1
                            break
                        }
                        if Self.closes(next, fence) {
                            closed = true
                            break
                        }
                        body.append(Self.dropIndent(next, up: fence.indent))
                    }
                    addCode(fence, body: body.joined(separator: "\n"), closed: closed)
                } else if let end = addTable(at: index - 1, in: lines) {
                    index = end
                } else {
                    add(line)
                }
            }
            flushParagraph()
            flushList()
        }

        /// A table that starts at the line: a table can start right after a paragraph line; under an item it belongs to
        /// the item (and a heading may be indented as much as the item more). Returns where the line after it is.
        private mutating func addTable(at start: Int, in lines: [String]) -> Int? {
            let owner = activeOwner(forIndent: Self.indent(of: lines[start]))
            let extra = owner.map { items[$0].indent } ?? 0
            guard
                let found = Tables.table(
                    at: start, in: lines, extraIndent: extra, containerIndent: owner.map { items[$0].indent })
            else { return nil }
            addBlock(.table(found.table), to: owner)
            return found.end
        }

        /// A fence right after the marker of an item (`- ```sh`) starts the code of that item.
        private mutating func openFenceOfItem(_ line: String) -> Fence? {
            guard let marker = Self.marker(of: line), var fence = Self.fence(of: marker.content),
                canStartItem(marker)
            else { return nil }
            flushParagraph()
            startItem(marker, text: "")
            fence.indent = marker.column
            return fence
        }

        private mutating func addBlock(_ block: AgentMarkdownBlock, to owner: Int?) {
            flushParagraph()
            if let owner {
                items[owner].children.append(Child(after: items.count, block: block))
                close(after: owner)
                open = .none
                blankBefore = false
            } else {
                flushList()
                blocks.append(block)
            }
        }

        /// The deepest item that is not over and that a line with this indent is indented under.
        private func activeOwner(forIndent indent: Int) -> Int? {
            items.indices.last { !inactive.contains($0) && items[$0].indent < indent }
        }

        /// What a parent takes after its nested items closes them (the later blocks are the parent's).
        private mutating func close(after owner: Int) {
            for index in (owner + 1)..<max(items.count, owner + 1) { inactive.insert(index) }
        }

        private mutating func startItem(_ marker: Marker, text: String) {
            for index in items.indices where items[index].indent >= marker.indent { inactive.insert(index) }
            items.append(
                FlatItem(
                    indent: marker.indent, isOrdered: marker.isOrdered, number: marker.number, kind: marker.kind,
                    text: text))
            open = .text(items.count - 1)
            blankBefore = false
        }

        private mutating func add(_ line: String) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flushParagraph()
                blankBefore = !items.isEmpty
                return
            }
            let indent = Self.indent(of: line)
            // A heading or a rule indented under an item belongs to the item (the list goes on after it).
            let owner = activeOwner(forIndent: indent)
            if let level = Self.heading(trimmed, line, extraIndent: owner.map { items[$0].indent } ?? 0) {
                addBlock(.heading(level: level.level, text: level.text), to: owner)
            } else if Self.isRule(trimmed) {
                addBlock(.rule, to: owner)
            } else if let marker = Self.marker(of: line), canStartItem(marker) {
                flushParagraph()
                startItem(marker, text: marker.content)
            } else if !items.isEmpty {
                // After a blank line the text belongs to the list only when it is indented under one of its items
                // (not just under the last one).
                if blankBefore && activeOwner(forIndent: indent) == nil {
                    flushList()
                    paragraph = [trimmed]
                } else {
                    continueItem(with: trimmed, indent: indent, afterBlank: blankBefore)
                }
                blankBefore = false
            } else {
                paragraph.append(trimmed)
            }
        }

        /// A numbered line that is not `1.` does not interrupt a paragraph (a year at the end of a sentence).
        private func canStartItem(_ marker: Marker) -> Bool {
            paragraph.isEmpty || !marker.isOrdered || marker.number == 1
        }

        /// The next line of an item (also a lazy continuation without the indent). After a block of the item (code) it
        /// is a new paragraph of the item, so the order of the answer is kept.
        private mutating func continueItem(with text: String, indent: Int, afterBlank: Bool) {
            let owner = activeOwner(forIndent: indent)
            // After a blank line it is a new paragraph (of the item it is indented under).
            if afterBlank {
                addParagraph(text, to: owner ?? items.count - 1)
                return
            }
            switch open {
            case .text(let index):
                // A lazy continuation of the paragraph (also without the indent).
                items[index].text += (items[index].text.isEmpty ? "" : "\n") + text
            case .child(let index, let child):
                if case .paragraph(let before) = items[index].children[child].block {
                    items[index].children[child].block = .paragraph(before + "\n" + text)
                }
            case .none:
                // Right after a block (code, heading, rule) a line is no lazy continuation: indented under an item it is
                // a new paragraph of the item, without the indent the list is over.
                if let owner {
                    addParagraph(text, to: owner)
                } else {
                    flushList()
                    paragraph = [text]
                }
            }
        }

        private mutating func addParagraph(_ text: String, to owner: Int) {
            items[owner].children.append(Child(after: items.count, block: .paragraph(text)))
            close(after: owner)
            open = .child(item: owner, index: items[owner].children.count - 1)
        }

        private mutating func addCode(_ fence: Fence, body: String, closed: Bool) {
            let block = AgentMarkdownBlock.code(language: fence.language, text: body, isClosed: closed)
            if let owner = activeOwner(forIndent: fence.indent) {
                items[owner].children.append(Child(after: items.count, block: block))
                close(after: owner)
                open = .none
                blankBefore = false
                return
            }
            flushParagraph()
            flushList()
            blocks.append(block)
        }

        private mutating func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(paragraph.joined(separator: "\n")))
            paragraph = []
        }

        private mutating func flushList() {
            guard !items.isEmpty else { return }
            blocks += Self.tree(items[...])
            items = []
            inactive = []
            open = .none
            blankBefore = false
        }

        /// Items deeper than an item are its children; the list changes when the kind of the marker does.
        private static func tree(_ flat: ArraySlice<FlatItem>) -> [AgentMarkdownBlock] {
            var result: [AgentMarkdownBlock] = []
            var current: AgentMarkdownList?
            var currentKind: Character = " "
            var index = flat.startIndex
            while index < flat.endIndex {
                let item = flat[index]
                var end = index + 1
                while end < flat.endIndex, flat[end].indent > item.indent { end += 1 }
                // The nested items and the blocks of the item come in the order they were sent.
                var children: [AgentMarkdownBlock] = []
                var cursor = index + 1
                for child in item.children {
                    let boundary = min(max(child.after, cursor), end)
                    if boundary > cursor { children += tree(flat[cursor..<boundary]) }
                    cursor = boundary
                    children.append(child.block)
                }
                children += tree(flat[cursor..<end])
                let entry = AgentMarkdownList.Item(text: item.text, children: children)
                if var list = current, list.isOrdered == item.isOrdered, currentKind == item.kind {
                    list.items.append(entry)
                    current = list
                } else {
                    if let list = current { result.append(.list(list)) }
                    current = AgentMarkdownList(isOrdered: item.isOrdered, start: item.number, items: [entry])
                    currentKind = item.kind
                }
                index = end
            }
            if let list = current { result.append(.list(list)) }
            return result
        }

        // MARK: Lines

        struct Fence {
            var character: Character
            var length: Int
            var indent: Int
            var language: String?
        }

        static func fence(of line: String) -> Fence? {
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
            let length = trimmed.prefix { $0 == first }.count
            guard length >= 3 else { return nil }
            let info = trimmed.dropFirst(length).trimmingCharacters(in: .whitespaces)
            // A backtick fence cannot have a backtick in its info string (`` ```code``` `` is inline code).
            if first == "`", info.contains("`") { return nil }
            let language = info.split(separator: " ").first.map(String.init)
            return Fence(character: first, length: length, indent: indent(of: line), language: language)
        }

        static func closes(_ line: String, _ fence: Fence) -> Bool {
            // The closing fence is indented by at most three spaces more than the opening one (a tab counts as four): a
            // more indented line is a line of the code, for example a fence of a Markdown example.
            guard indent(of: line) <= fence.indent + 3 else { return false }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return trimmed.count >= fence.length && trimmed.allSatisfy { $0 == fence.character }
        }

        static func dropIndent(_ line: String, up count: Int) -> String {
            // By columns, a tab goes to the next multiple of four (as `indent(of:)` counts it); a tab that reaches past the
            // container leaves the rest of its columns as spaces, so the code keeps what is beyond the container.
            var column = 0
            var rest = Substring(line)
            while column < count, let first = rest.first, first == " " || first == "\t" {
                let next = first == " " ? column + 1 : (column / 4 + 1) * 4
                rest = rest.dropFirst()
                if next > count {
                    return String(repeating: " ", count: next - count) + rest
                }
                column = next
            }
            return String(rest)
        }

        static func indent(of line: String) -> Int {
            var width = 0
            for character in line {
                if character == " " {
                    width += 1
                } else if character == "\t" {
                    width = (width / 4 + 1) * 4
                } else {
                    break
                }
            }
            return width
        }

        static func heading(
            _ trimmed: String, _ line: String, extraIndent: Int = 0
        ) -> (level: Int, text: String)? {
            guard indent(of: line) < 4 + extraIndent else { return nil }
            let level = trimmed.prefix { $0 == "#" }.count
            guard (1...6).contains(level) else { return nil }
            let rest = trimmed.dropFirst(level)
            guard rest.isEmpty || rest.first == " " else { return nil }
            var text = rest.trimmingCharacters(in: .whitespaces)
            // The closing `#`s of `## Title ##`: a space must be before them (`## C#` is the title "C#").
            let marks = text.reversed().prefix { $0 == "#" }.count
            if marks > 0 {
                let before = text.dropLast(marks)
                if before.isEmpty || before.last == " " || before.last == "\t" {
                    text = before.trimmingCharacters(in: .whitespaces)
                }
            }
            return (level, text)
        }

        static func isRule(_ trimmed: String) -> Bool {
            guard let first = trimmed.first, "-*_".contains(first) else { return false }
            let marks = trimmed.filter { $0 != " " }
            return marks.count >= 3 && marks.allSatisfy { $0 == first }
        }

        /// `- text`, `* text`, `+ text`, `1. text`, `1) text` (also with nothing after the marker yet).
        static func marker(of line: String) -> Marker? {
            let width = indent(of: line)
            let rest = line.drop { $0 == " " || $0 == "\t" }
            guard let first = rest.first else { return nil }
            var number = 0
            var isOrdered = false
            var kind = first
            var afterMarker: Substring
            if "-*+".contains(first) {
                afterMarker = rest.dropFirst()
            } else if first.isASCII, first.isNumber {
                let digits = rest.prefix { $0.isASCII && $0.isNumber }
                guard digits.count <= 9, let value = Int(digits) else { return nil }
                let after = rest.dropFirst(digits.count)
                guard let separator = after.first, separator == "." || separator == ")" else { return nil }
                number = value
                kind = separator
                isOrdered = true
                afterMarker = after.dropFirst()
            } else {
                return nil
            }
            if let next = afterMarker.first, next != " ", next != "\t" { return nil }
            let spaces = afterMarker.prefix { $0 == " " }.count
            let content = afterMarker.trimmingCharacters(in: .whitespaces)
            // Five or more spaces after the marker: the content starts one space after it.
            let gap = content.isEmpty || spaces > 4 ? 1 : max(spaces, 1)
            let markerWidth = rest.count - afterMarker.count
            return Marker(
                indent: width, isOrdered: isOrdered, number: number, kind: kind, content: content,
                column: width + markerWidth + gap)
        }
    }
}

// MARK: Tables

extension AgentMarkdown {
    fileprivate enum Tables {

        /// A table starting at `start`: a header row and a delimiter row (`|---|:-:|--:|`) with as many cells, then the
        /// rows up to a blank line or a line without `|`. While the answer streams, the delimiter row that is still
        /// being written (the last line, fewer cells) already makes the table; without a delimiter row it is a paragraph.
        fileprivate static func table(
            at start: Int, in lines: [String], extraIndent: Int = 0, containerIndent: Int? = nil
        ) -> (table: AgentMarkdownTable, end: Int)? {
            guard start + 1 < lines.count, lines[start].contains("|"), lines[start + 1].contains("|"),
                !startsOtherBlock(lines[start], extraIndent: extraIndent)
            else { return nil }
            let header = cells(of: lines[start])
            let delimiter = cells(of: lines[start + 1])
            let isLast = start + 2 == lines.count
            // The delimiter row that is still being written ends with a lone `:` (`|---|:` on the way to `|---|:-:|`).
            let cellsAreValid = delimiter.enumerated().allSatisfy { index, cell in
                isDelimiterCell(cell) || (isLast && index == delimiter.count - 1 && cell == ":")
            }
            guard !header.isEmpty, !delimiter.isEmpty, cellsAreValid else { return nil }
            guard delimiter.count == header.count || (isLast && delimiter.count < header.count) else { return nil }
            var alignments = delimiter.map { cell -> AgentMarkdownTable.Alignment in
                let starts = cell.hasPrefix(":")
                let ends = cell.hasSuffix(":") && cell != ":"
                return starts && ends ? .center : ends ? .trailing : .leading
            }
            alignments += Array(repeating: .leading, count: header.count - alignments.count)
            var rows: [[String]] = []
            var end = start + 2
            while end < lines.count, isRow(lines[end], extraIndent: extraIndent, containerIndent: containerIndent) {
                var row = cells(of: lines[end])
                if row.count > header.count { row = Array(row.prefix(header.count)) }
                row += Array(repeating: "", count: header.count - row.count)
                rows.append(row)
                end += 1
            }
            return (AgentMarkdownTable(alignments: alignments, header: header, rows: rows), end)
        }

        /// A row of the table: it has a `|`, is not another block and does not leave the item the table is under (a line
        /// indented as the item or less is outside it, as for the code of an item).
        fileprivate static func isRow(_ line: String, extraIndent: Int, containerIndent: Int?) -> Bool {
            if let containerIndent, Parser.indent(of: line) <= containerIndent { return false }
            return line.contains("|") && Parser.fence(of: line) == nil
                && !startsOtherBlock(line, extraIndent: extraIndent)
        }

        /// A line that is an item of a list or a heading is not a row of a table (`- a | b`, `# Title | x`).
        /// `extraIndent` is the indent of the item the table is under: a heading may be indented that much more.
        fileprivate static func startsOtherBlock(_ line: String, extraIndent: Int) -> Bool {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return Parser.marker(of: line) != nil || Parser.heading(trimmed, line, extraIndent: extraIndent) != nil
        }

        /// `---`, `:--`, `--:`, `:-:` (any number of dashes).
        fileprivate static func isDelimiterCell(_ cell: String) -> Bool {
            var rest = Substring(cell)
            if rest.first == ":" { rest = rest.dropFirst() }
            if rest.last == ":" { rest = rest.dropLast() }
            return !rest.isEmpty && rest.allSatisfy { $0 == "-" }
        }

        /// The cells of a row: split at `|` that is not escaped (`\|` is a pipe in the text), without the pipes at the
        /// edges, trimmed.
        fileprivate static func cells(of line: String) -> [String] {
            var text = Substring(line.trimmingCharacters(in: .whitespaces))
            if text.first == "|" { text = text.dropFirst() }
            var result: [String] = []
            var current = ""
            var endedWithPipe = false
            var iterator = text.makeIterator()
            while let character = iterator.next() {
                endedWithPipe = false
                if character == "\\" {
                    // A pair of backslashes is one (escaped) backslash and takes no part in escaping the next `|`, as in
                    // `unescapedPipes` of MarkdownKit; `\|` is a pipe in the text. Other backslashes stay for the inline
                    // parser.
                    var lookahead = iterator
                    switch lookahead.next() {
                    case "|":
                        iterator = lookahead
                        current.append("|")
                    case "\\":
                        iterator = lookahead
                        current.append("\\\\")
                    default:
                        current.append(character)
                    }
                } else if character == "|" {
                    result.append(current.trimmingCharacters(in: .whitespaces))
                    current = ""
                    endedWithPipe = true
                } else {
                    current.append(character)
                }
            }
            if !endedWithPipe { result.append(current.trimmingCharacters(in: .whitespaces)) }
            return result
        }
    }
}
