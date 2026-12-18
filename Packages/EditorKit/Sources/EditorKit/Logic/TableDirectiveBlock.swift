import Foundation

/// A comment `<!-- table … -->` right above a table (docs/22, "Zápis"): the lines of the comment between the
/// opening line and `-->` belong to the columns of the table, from the left.
public struct TableDirectiveBlock: Equatable, Sendable {
    /// What the editor shows at the end of a directive line.
    public enum Hint: Equatable, Sendable {
        /// The name of the column from the header of the table.
        case column(String)
        /// The line has no column: the table has fewer columns.
        case missing
        /// The header is not known (a CSV file that cannot be read).
        case none
    }

    public struct Line: Equatable, Sendable {
        /// The line without its terminator, in the text of the note.
        public var range: NSRange
        public var hint: Hint
    }

    public var lines: [Line]
    /// The comment stands above a table or an embedded CSV file, so it works. A comment that does not is an
    /// ordinary one; it is still found, so that what the editor drew on it can be taken away.
    public var isActive = true
    /// From the opening line to the delimiter row of the table, or to the last directive line when there is no table.
    public var range: NSRange

    static let maxLines = 1_000
    private static let upwardLimit = 400

    // MARK: Finding

    /// The blocks that the lines of `range` belong to, or that start in them. The header and the delimiter row of
    /// the table count as belonging to the block: the names of the columns come from them. `isCode` says whether the
    /// line at an offset is in a fenced code block (a comment there is text). `embedHeader` gives the names of the
    /// columns of a CSV file that the line below the comment embeds.
    public static func blocks(
        in text: NSString, overlapping range: NSRange, isCode: (Int) -> Bool = { _ in false },
        embedHeader: ((String, Bool) -> [String]?)? = nil
    ) -> [TableDirectiveBlock] {
        guard text.length > 0 else { return [] }
        let start = min(max(range.location, 0), text.length)
        let end = min(NSMaxRange(range), text.length)
        // The cheap test that keeps notes without a comment out of the line scan: the opening line is near.
        let from = max(0, start - 20_000)
        guard text.range(of: "<!--", range: NSRange(location: from, length: end - from)).location != NSNotFound
        else { return [] }
        var location = openingLine(above: start, in: text) ?? start
        var result: [TableDirectiveBlock] = []
        while location <= end {
            let line = parts(in: text, at: location)
            let found =
                text.range(of: "<!--", range: line.content).location != NSNotFound
                && isOpening(text.substring(with: line.content)) && !isCode(line.content.location)
            if found, let block = block(at: line.content.location, in: text, embedHeader: embedHeader) {
                result.append(block)
                location = max(NSMaxRange(block.range), NSMaxRange(line.full))
            } else {
                location = NSMaxRange(line.full)
            }
            if NSMaxRange(line.full) >= text.length { break }
        }
        return result
    }

    /// The start of the opening line of the comment that the line at `offset` may belong to: the line itself or one
    /// of the lines above it; the header and the delimiter row of the table below the comment count too.
    private static func openingLine(above offset: Int, in text: NSString) -> Int? {
        var line = parts(in: text, at: offset)
        for step in 0..<upwardLimit {
            let content = text.substring(with: line.content)
            if isOpening(content) { return line.content.location }
            if content.trimmingCharacters(in: .whitespaces) == "-->", step > 3 { return nil }
            guard line.full.location > 0 else { return nil }
            line = parts(in: text, at: line.full.location - 1)
        }
        return nil
    }

    /// A line with the containers around it taken away (docs/22): the markers of the blockquotes (`> > `, a callout
    /// is a quote too) and the spaces before the content. `depth` counts the quotes, `indent` the spaces that stood
    /// between the last marker (and its one optional space) and the content.
    private struct Row {
        var full: NSRange
        var content: NSRange
        var depth: Int
        var indent: Int
    }

    private static func parts(in text: NSString, at offset: Int) -> Row {
        let line = text.lineParts(at: offset)
        let end = NSMaxRange(line.content)
        var position = line.content.location
        var depth = 0
        var indent = 0
        while true {
            var next = position
            while next < end, text.character(at: next) == 0x20 || text.character(at: next) == 0x09 { next += 1 }
            if next < end, text.character(at: next) == 0x3E {
                depth += 1
                position = next + 1
                if position < end, text.character(at: position) == 0x20 { position += 1 }
            } else {
                indent = next - position
                position = next
                break
            }
        }
        return Row(
            full: line.full, content: NSRange(location: position, length: end - position), depth: depth,
            indent: indent)
    }

    /// The width of the list markers in front of the comment (`- `, `1. `), 0 when there is none; `nil` when the
    /// line is not the opening line of a table comment.
    private static func openingMarker(_ content: String) -> Int? {
        var rest = Substring(content)
        var width = 0
        while let marker = try? #/^(?:[-*+]|\d{1,9}[.)])[ \t]+/#.firstMatch(in: rest) {
            width += marker.0.count
            rest = rest.dropFirst(marker.0.count)
        }
        let trimmed = rest.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("<!--") else { return nil }
        let after = trimmed.dropFirst(4)
        guard let first = after.first, first == " " || first == "\t" else { return nil }
        let word = after.drop { $0 == " " || $0 == "\t" }
        guard word.lowercased().hasPrefix("table") else { return nil }
        let next = word.dropFirst(5).first
        return next == nil || next == " " || next == "\t" ? width : nil
    }

    static func isOpening(_ line: String) -> Bool { openingMarker(line) != nil }

    /// Where the comment stands: the rows that belong to its table have the same quotes around them, and, when the
    /// comment is in a list item, are indented at least as far as the item's content.
    private struct Container {
        var depth: Int
        var indent: Int

        func holds(_ row: Row) -> Bool { row.depth == depth && row.indent >= indent }
    }

    private static func block(
        at opening: Int, in text: NSString, embedHeader: ((String, Bool) -> [String]?)?
    ) -> TableDirectiveBlock? {
        let first = parts(in: text, at: opening)
        let marker = openingMarker(text.substring(with: first.content)) ?? 0
        let container = Container(depth: first.depth, indent: marker == 0 ? 0 : first.indent + marker)
        var directives: [NSRange] = []
        var line = first
        var closed = false
        while NSMaxRange(line.full) < text.length, directives.count < maxLines {
            line = parts(in: text, at: NSMaxRange(line.full))
            guard line.depth == container.depth else { break }
            if text.substring(with: line.content).trimmingCharacters(in: .whitespaces) == "-->" {
                closed = true
                break
            }
            directives.append(line.content)
        }
        guard closed, !directives.isEmpty else { return nil }
        let closing = NSMaxRange(line.content)
        let found = container.holds(line) ? table(below: line, in: text, container, embedHeader) : nil
        let lines = directives.enumerated().map { index, range in
            Line(range: range, hint: found.map { hint(index, $0.names) } ?? .none)
        }
        return TableDirectiveBlock(
            lines: lines, isActive: found != nil,
            range: NSRange(location: opening, length: (found?.end ?? closing) - opening))
    }

    private static func hint(_ index: Int, _ names: [String]?) -> Hint {
        guard let names else { return .none }
        return index < names.count ? .column(names[index]) : .missing
    }

    /// What stands below the closing line: the names of the columns (`nil` when they are not known) and where the
    /// header ends, or `nil` when it is not a table or an embedded CSV file in the same container as the comment
    /// (then the comment is an ordinary one).
    private static func table(
        below closing: Row, in text: NSString, _ container: Container, _ embedHeader: ((String, Bool) -> [String]?)?
    ) -> (names: [String]?, end: Int)? {
        guard NSMaxRange(closing.full) < text.length else { return nil }
        var below = parts(in: text, at: NSMaxRange(closing.full))
        guard container.holds(below) else { return nil }
        if let embed = embeddedCSV(text.substring(with: below.content)) {
            return (embedHeader?(embed.target, embed.isWikilink), NSMaxRange(below.content))
        }
        // An optional caption `[Text]` stands above the header.
        let caption = text.substring(with: below.content).trimmingCharacters(in: .whitespaces)
        if caption.hasPrefix("["), caption.hasSuffix("]"), NSMaxRange(below.full) < text.length {
            below = parts(in: text, at: NSMaxRange(below.full))
            guard container.holds(below) else { return nil }
        }
        guard NSMaxRange(below.full) < text.length else { return nil }
        let delimiter = parts(in: text, at: NSMaxRange(below.full))
        // A heading with a setext underline has no pipes: it is a table only with them.
        guard container.holds(delimiter), text.substring(with: delimiter.content).contains("|") else { return nil }
        let marks = cells(of: delimiter.content, in: text)
        let header = cells(of: below.content, in: text)
        guard TableAlign.alignments(of: marks) != nil, header.count == marks.count else { return nil }
        return (header.map { $0.text.replacingOccurrences(of: "\\|", with: "|") }, NSMaxRange(delimiter.content))
    }

    private static func cells(of range: NSRange, in text: NSString) -> [TableAlign.Cell] {
        TableAlign.cells(
            of: TableAlign.Line(start: range.location, contentEnd: NSMaxRange(range), end: NSMaxRange(range)),
            in: text)
    }

    /// The target of an embed of a CSV file (`![[data.csv]]`, `![](data.csv)`) that makes the whole line, and
    /// whether it is a wikilink (it is looked up differently from an image).
    static func embeddedCSV(_ line: String) -> (target: String, isWikilink: Bool)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let patterns = [
            (#"^!\[\[([^\]|#]+\.csv)(?:[|#][^\]]*)?\]\]$"#, true), (#"^!\[[^\]]*\]\(([^)]+\.csv)\)$"#, false),
        ]
        for (pattern, isWikilink) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let whole = NSRange(location: 0, length: (trimmed as NSString).length)
            if let match = regex.firstMatch(in: trimmed, range: whole) {
                return ((trimmed as NSString).substring(with: match.range(at: 1)), isWikilink)
            }
        }
        return nil
    }
}
