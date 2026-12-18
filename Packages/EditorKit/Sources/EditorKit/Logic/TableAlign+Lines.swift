import Foundation
import MarkdownKit

/// Which lines of the note can be rows of a table. Whether a line is a table row at all is decided by the
/// tokenizer of `MarkdownKit` (so code fences, frontmatter, math, quotes and list items are excluded as
/// everywhere in the editor); what is left here is what the tokenizer does not know: HTML blocks, captions and
/// multiline rows of MultiMarkdown.
extension TableAlign {
    struct Line {
        var start: Int
        var contentEnd: Int
        var end: Int
        var isCandidate = false
        var continuesRow = false
        /// The line is in a raw HTML block, where the preview keeps the text as it is.
        var isHTML = false
    }

    static let space: unichar = 0x20
    static let tab: unichar = 0x09
    static let pipe: unichar = 0x7C
    static let backslash: unichar = 0x5C

    static func scanLines(_ text: NSString) -> [Line] {
        var lines: [Line] = []
        var start = 0
        let length = text.length
        while start <= length {
            var end = start
            while end < length, text.character(at: end) != 0x0A, text.character(at: end) != 0x0D { end += 1 }
            var next = end
            if next < length {
                let crlf = text.character(at: end) == 0x0D && next + 1 < length && text.character(at: next + 1) == 0x0A
                next += crlf ? 2 : 1
            }
            lines.append(Line(start: start, contentEnd: end, end: next))
            if next >= length {
                // A text that ends with a line break has an empty line behind it, where the caret can be.
                if next > end { lines.append(Line(start: length, contentEnd: length, end: length)) }
                break
            }
            start = next
        }
        markCandidates(&lines, text)
        return lines
    }

    private static func markCandidates(_ lines: inout [Line], _ text: NSString) {
        let tokenizer = MarkdownTokenizer(text as String)
        var isTableLine = [Bool](repeating: false, count: lines.count)
        var isOtherBlock = [Bool](repeating: false, count: lines.count)
        var isCode = [Bool](repeating: false, count: lines.count)
        for token in tokenizer.tokens {
            switch token.kind {
            case .tableHeader, .tableDelimiter, .tableRow:
                if let index = lineIndex(of: token.range.lowerBound, in: lines) { isTableLine[index] = true }
            case .frontmatter, .codeBlock, .codeFence, .indentedCode, .mathBlock, .comment:
                for index in lineRange(of: token.range, in: lines) {
                    isOtherBlock[index] = true
                    if token.kind != .comment { isCode[index] = true }
                }
            default:
                break
            }
        }
        markSingleDashTables(&isTableLine, isOtherBlock, lines, text)
        var html: HTMLBlock?
        var codeUntil = -1
        for index in lines.indices {
            let range = NSRange(location: lines[index].start, length: lines[index].contentEnd - lines[index].start)
            if let open = html {
                lines[index].isHTML = true
                if open.closes(text, range) { html = nil }
                continue
            }
            // Code, frontmatter and math are no HTML: a tag in them opens no block. The tokenizer does not know HTML
            // blocks, so only a token that starts outside of one counts (a fence inside `<pre>` pairs with a later
            // one). A comment is no reason to skip a line (`<pre> %%x%%` still opens a block).
            if index > codeUntil { codeUntil = codeRunEnd(isCode, startingAt: index) ?? codeUntil }
            if index > codeUntil, let opened = HTMLBlock.opening(text, range) {
                lines[index].isHTML = true
                if !opened.closes(text, range, isOpeningLine: true) { html = opened }
                continue
            }
            guard isTableLine[index], isCandidateLine(text, range) else { continue }
            lines[index].isCandidate = true
            lines[index].continuesRow = continuesRow(text, range)
        }
    }

    private static func lineRange(of range: Range<Int>, in lines: [Line]) -> Range<Int> {
        guard let first = lineIndex(of: range.lowerBound, in: lines),
            let last = lineIndex(of: max(range.lowerBound, range.upperBound - 1), in: lines)
        else { return 0..<0 }
        return first..<(last + 1)
    }

    /// The last line of the run of code lines that starts at `index`, `nil` when none starts there. A run is
    /// looked at only where it starts, so one that started inside an HTML block is no code.
    private static func codeRunEnd(_ isCode: [Bool], startingAt index: Int) -> Int? {
        guard isCode[index], index == 0 || !isCode[index - 1] else { return nil }
        var end = index
        while end + 1 < isCode.count, isCode[end + 1] { end += 1 }
        return end
    }

    private static func isSingleDashDelimiter(_ text: NSString, _ line: Line) -> Bool {
        let at = line.start + indent(text, NSRange(location: line.start, length: line.contentEnd - line.start))
        return at + 1 < line.contentEnd && text.character(at: at) == 0x2D && isBlank(text.character(at: at + 1))
    }

    /// A delimiter row the tokenizer does not take for one is found here when the preview reads it as the delimiter
    /// of a table: one that starts with a single dash and a space (`- | -`, a list item for the tokenizer), or one
    /// under a header with a pipe in a code span (`` `a|b` ``, which the tokenizer counts as a boundary). The header
    /// is the line before it, the rows go on up to a blank line or the start of another block.
    private static func markSingleDashTables(
        _ isTableLine: inout [Bool], _ isOtherBlock: [Bool], _ lines: [Line], _ text: NSString
    ) {
        guard lines.count > 1 else { return }
        for index in 1..<lines.count
        where !isTableLine[index] && !isTableLine[index - 1] && !isOtherBlock[index] && !isOtherBlock[index - 1] {
            let line = lines[index]
            let range = NSRange(location: line.start, length: line.contentEnd - line.start)
            let header = lines[index - 1]
            let headerRange = NSRange(location: header.start, length: header.contentEnd - header.start)
            guard indent(text, range) <= 3, isCandidateLine(text, range), isCandidateLine(text, headerRange),
                !startsBlock(text, headerRange)
            else { continue }
            let marks = cells(of: line, in: text)
            guard alignments(of: marks) != nil, cells(of: header, in: text).count == marks.count else { continue }
            // Under another line the header may be a lazy continuation of a quote or list paragraph, which the
            // tokenizer rejects on purpose; only the single-dash form was recognized here before.
            if !isSingleDashDelimiter(text, line), index >= 2, lines[index - 2].contentEnd > lines[index - 2].start {
                continue
            }
            isTableLine[index - 1] = true
            isTableLine[index] = true
            var row = index + 1
            while row < lines.count, lines[row].contentEnd > lines[row].start {
                let rowRange = NSRange(location: lines[row].start, length: lines[row].contentEnd - lines[row].start)
                if startsBlock(text, rowRange) || isOtherBlock[row] { break }
                isTableLine[row] = true
                row += 1
            }
        }
    }

    /// A heading (`#` to `######` and a space) or a list item (`-`, `*`, `+` or `1.` and a space).
    private static func startsBlock(_ text: NSString, _ range: NSRange) -> Bool {
        let start = range.location + indent(text, range)
        let end = range.location + range.length
        func unit(_ index: Int) -> unichar? { index < end ? text.character(at: index) : nil }
        func isGap(_ value: unichar?) -> Bool { value == nil || value == space || value == tab }
        var i = start
        while unit(i) == 0x23 { i += 1 }
        if i > start { return i - start <= 6 && isGap(unit(i)) }
        if let head = unit(start), head == 0x2D || head == 0x2A || head == 0x2B { return isGap(unit(start + 1)) }
        while let digit = unit(i), (0x30...0x39).contains(digit) { i += 1 }
        if i > start, i - start <= 9, let mark = unit(i), mark == 0x2E || mark == 0x29 { return isGap(unit(i + 1)) }
        return false
    }

    static func indent(_ text: NSString, _ range: NSRange) -> Int {
        var i = range.location
        while i < range.location + range.length, text.character(at: i) == space { i += 1 }
        return i - range.location
    }

    static func isBlank(_ unit: unichar) -> Bool { unit == space || unit == tab }

    /// A line that can be a row of a table: indented by at most three spaces, not a quote, with a pipe, and not a
    /// caption.
    private static func isCandidateLine(_ text: NSString, _ range: NSRange) -> Bool {
        let lead = indent(text, range)
        guard lead < range.length else { return false }
        let first = text.character(at: range.location + lead)
        guard lead <= 3, first != 0x3E, first != tab else { return false }
        guard !isCaption(text, range, at: range.location + lead) else { return false }
        return !pipes(in: text, range, from: range.location + lead).isEmpty
    }

    /// The caption of a MultiMarkdown table: the whole line is `[text]`, optionally followed by `[id]`.
    static func isCaption(_ text: NSString, _ range: NSRange, at start: Int) -> Bool {
        var end = range.location + range.length
        while end > start, isBlank(text.character(at: end - 1)) { end -= 1 }
        guard end - start >= 2, text.character(at: start) == 0x5B, text.character(at: end - 1) == 0x5D else {
            return false
        }
        var i = start + 1
        while i < end, text.character(at: i) != 0x5D {
            i += text.character(at: i) == backslash ? 2 : 1
        }
        guard i < end else { return false }
        if i == end - 1 { return true }
        // `[text][id]`: what follows the first `]` is one more bracket pair with no `]` inside
        guard text.character(at: i + 1) == 0x5B else { return false }
        return !(i + 2..<end - 1).contains { text.character(at: $0) == 0x5D }
    }

    /// Whether the row goes on in the next line: the last character is a backslash (a multiline table row).
    private static func continuesRow(_ text: NSString, _ range: NSRange) -> Bool {
        var end = range.location + range.length
        while end > range.location, isBlank(text.character(at: end - 1)) { end -= 1 }
        return end > range.location && text.character(at: end - 1) == backslash
    }

    /// Offsets of the `|` that separate cells: not `\|` and not inside a code span (a run of backticks up to
    /// the next run of the same length), as the preview reads a row.
    static func pipes(in text: NSString, _ range: NSRange, from: Int) -> [Int] {
        var result: [Int] = []
        var i = from
        let end = range.location + range.length
        func run(at index: Int) -> Int {
            var count = 0
            while index + count < end, text.character(at: index + count) == 0x60 { count += 1 }
            return count
        }
        while i < end {
            let unit = text.character(at: i)
            if unit == backslash {
                // The preview takes a pipe after any number of backslashes as escaped (`\\|` too).
                var next = i + 1
                while next < end, text.character(at: next) == backslash { next += 1 }
                if next < end, text.character(at: next) == pipe {
                    i = next + 1
                } else {
                    // Pairs of backslashes escape each other, a lone one the character after it (one pass).
                    i += (next - i + 1) / 2 * 2
                }
            } else if unit == 0x60 {
                let opening = run(at: i)
                var scan = i + opening
                var closing: Int?
                while scan < end {
                    if text.character(at: scan) == 0x60 {
                        let length = run(at: scan)
                        if length == opening {
                            closing = scan + length
                            break
                        }
                        scan += length
                    } else {
                        scan += 1
                    }
                }
                i = closing ?? i + opening
            } else {
                if unit == pipe { result.append(i) }
                i += 1
            }
        }
        return result
    }

    static func lineIndex(of location: Int, in lines: [Line]) -> Int? {
        guard !lines.isEmpty else { return nil }
        var low = 0
        var high = lines.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lines[mid].start <= location { low = mid } else { high = mid - 1 }
        }
        return low
    }
}

/// A raw HTML block (CommonMark types 1, 2 and 6): the preview keeps its content as it is, so no table starts in it.
struct HTMLBlock {
    /// What ends it: a closing tag or `-->` on a line, or a blank line (`nil`).
    var terminator: String?

    private static let rawTags = ["pre", "script", "style", "textarea"]
    private static let blockTags: Set<String> = [
        "address", "article", "aside", "blockquote", "body", "caption", "center", "col", "colgroup", "dd", "details",
        "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "frame",
        "frameset", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hr", "html", "iframe", "legend", "li",
        "link", "main", "menu", "menuitem", "nav", "noframes", "ol", "optgroup", "option", "p", "param", "section",
        "source", "summary", "table", "tbody", "td", "tfoot", "th", "thead", "title", "tr", "track", "ul",
    ]

    static func opening(_ text: NSString, _ range: NSRange) -> HTMLBlock? {
        let lead = TableAlign.indent(text, range)
        guard lead <= 3, lead < range.length, text.character(at: range.location + lead) == 0x3C else { return nil }
        let line = text.substring(with: NSRange(location: range.location + lead, length: range.length - lead))
            .lowercased()
        if line.hasPrefix("<!--") { return HTMLBlock(terminator: "-->") }
        for tag in rawTags where startsTag(line, tag) { return HTMLBlock(terminator: "</" + tag + ">") }
        var name = line.dropFirst()
        if name.hasPrefix("/") { name = name.dropFirst() }
        let word = name.prefix { $0.isLetter || $0.isNumber }
        guard blockTags.contains(String(word)) else { return nil }
        let after = name.dropFirst(word.count).first
        guard after == nil || after == " " || after == "\t" || after == ">" || after == "/" else { return nil }
        return HTMLBlock(terminator: nil)
    }

    private static func startsTag(_ line: String, _ tag: String) -> Bool {
        guard line.hasPrefix("<" + tag) else { return false }
        let after = line.dropFirst(tag.count + 1).first
        return after == nil || after == " " || after == "\t" || after == ">"
    }

    /// Whether `range` ends the block; the opening line may end it too (`<pre>x</pre>`), a blank line ends the
    /// block of a block tag (and is not part of it, which makes no difference here).
    func closes(_ text: NSString, _ range: NSRange, isOpeningLine: Bool = false) -> Bool {
        guard let terminator else {
            return !isOpeningLine
                && text.substring(with: range).allSatisfy { $0 == " " || $0 == "\t" }
        }
        return text.substring(with: range).lowercased().contains(terminator)
    }
}
