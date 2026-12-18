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
        embedHeader: ((String) -> [String]?)? = nil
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

    /// The line at `offset` with its content after the markers of the blockquotes around it (`> > `): a table in a
    /// quote has its comment and rows there too.
    private static func parts(in text: NSString, at offset: Int) -> (full: NSRange, content: NSRange) {
        var parts = text.lineParts(at: offset)
        var start = parts.content.location
        let end = NSMaxRange(parts.content)
        while start < end {
            var next = start
            while next < end, text.character(at: next) == 0x20 || text.character(at: next) == 0x09 { next += 1 }
            guard next < end, text.character(at: next) == 0x3E else { break }
            start = next + 1
        }
        while start > parts.content.location, start < end, text.character(at: start) == 0x20 { start += 1 }
        if start > parts.content.location { parts.content = NSRange(location: start, length: end - start) }
        return parts
    }

    static func isOpening(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("<!--") else { return false }
        let rest = trimmed.dropFirst(4)
        guard let first = rest.first, first == " " || first == "\t" else { return false }
        let word = rest.drop { $0 == " " || $0 == "\t" }
        guard word.lowercased().hasPrefix("table") else { return false }
        let after = word.dropFirst(5).first
        return after == nil || after == " " || after == "\t"
    }

    private static func block(
        at opening: Int, in text: NSString, embedHeader: ((String) -> [String]?)?
    ) -> TableDirectiveBlock? {
        var directives: [NSRange] = []
        var line = parts(in: text, at: opening)
        var closed = false
        while NSMaxRange(line.full) < text.length, directives.count < maxLines {
            line = parts(in: text, at: NSMaxRange(line.full))
            if text.substring(with: line.content).trimmingCharacters(in: .whitespaces) == "-->" {
                closed = true
                break
            }
            directives.append(line.content)
        }
        guard closed, !directives.isEmpty else { return nil }
        let closing = NSMaxRange(line.content)
        let found = table(below: line, in: text, embedHeader: embedHeader)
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
    /// header ends, or `nil` when it is not a table or an embedded CSV file (then the comment is an ordinary one).
    private static func table(
        below closing: (full: NSRange, content: NSRange), in text: NSString, embedHeader: ((String) -> [String]?)?
    ) -> (names: [String]?, end: Int)? {
        guard NSMaxRange(closing.full) < text.length else { return nil }
        var below = parts(in: text, at: NSMaxRange(closing.full))
        if let target = embeddedCSV(text.substring(with: below.content)) {
            return (embedHeader?(target), NSMaxRange(below.content))
        }
        // An optional caption `[Text]` stands above the header.
        let caption = text.substring(with: below.content).trimmingCharacters(in: .whitespaces)
        if caption.hasPrefix("["), caption.hasSuffix("]"), NSMaxRange(below.full) < text.length {
            below = parts(in: text, at: NSMaxRange(below.full))
        }
        guard NSMaxRange(below.full) < text.length else { return nil }
        let delimiter = parts(in: text, at: NSMaxRange(below.full))
        // A heading with a setext underline has no pipes: it is a table only with them.
        guard text.substring(with: delimiter.content).contains("|") else { return nil }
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

    /// The target of an embed of a CSV file (`![[data.csv]]`, `![](data.csv)`) that makes the whole line.
    static func embeddedCSV(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        for pattern in [#"^!\[\[([^\]|#]+\.csv)(?:[|#][^\]]*)?\]\]$"#, #"^!\[[^\]]*\]\(([^)]+\.csv)\)$"#] {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let whole = NSRange(location: 0, length: (trimmed as NSString).length)
            if let match = regex.firstMatch(in: trimmed, range: whole) {
                return (trimmed as NSString).substring(with: match.range(at: 1))
            }
        }
        return nil
    }
}
