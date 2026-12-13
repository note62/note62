import Foundation
import MarkdownKit

/// The code block button of the bar above the iOS keyboard (docs/03). A fence is only a fence at the right
/// indent inside the right containers (a list item, a quote), and a fence that is not recognized turns the
/// backticks into text and can swallow what follows. So the prefix of the fence lines is not copied from the
/// text: candidates are made from the quote markers and indentation of the lines, and a candidate is used only
/// when `MarkdownKit` reads the result as one closed block that holds all the lines and leaves the rest of the
/// note as it was. When no candidate does, the command makes no edit.
extension EditorCommands {
    /// Fences the lines of the selection, or opens an empty block at the caret (on its own lines) with the
    /// caret inside. Not inside code or frontmatter.
    static func insertCodeBlock(in text: NSString, selection: NSRange, context: EditorContext) -> TextEdit? {
        guard context.lineKind == .plain else { return nil }
        let plan = selection.length > 0 ? selectionPlan(in: text, selection) : caretPlan(in: text, selection.location)
        guard let plan else { return nil }
        var before: CodeLines?
        for prefix in plan.candidates {
            let built = plan.build(prefix)
            let old = before ?? CodeLines(text)
            before = old
            let new = (text as NSString).replacingCharacters(in: built.edit.range, with: built.edit.replacement)
            if isClean(CodeLines(new as NSString), old: old, built: built, plan: plan) { return built.edit }
        }
        return nil
    }

    // MARK: Plans

    /// What is inserted for a prefix of the fence lines, and where the fences are in the new text.
    struct CodeBlockBuild {
        var edit: TextEdit
        var openOffset: Int
        var closeOffset: Int
    }

    /// The same insertion with different prefixes, and where the lines of the old text go.
    struct CodeBlockPlan {
        var candidates: [String]
        var build: (String) -> CodeBlockBuild
        /// How many lines in front of the first changed line stay as they were.
        var keptBefore = 0
        /// Lines after the block that are not compared: the rest of a split line gets a prefix.
        var tailSkip = 0
        /// The first line of the old text that the block does not replace or split, in the old text.
        var oldFirstLineAfter: Int
    }

    private static func selectionPlan(in text: NSString, _ selection: NSRange) -> CodeBlockPlan? {
        let lines = lineRanges(in: text, selection: selection)
        guard let first = lines.first, let last = lines.last else { return nil }
        let start = first.content.location
        let range = NSRange(location: start, length: last.content.location + last.content.length - start)
        let body = text.substring(with: range)
        let newline = firstTerminator(in: text)
        let fence = String(repeating: "`", count: fenceLength(around: body))
        let common = commonPrefix(of: lines.map { text.substring(with: $0.content) })
        let firstLine = text.substring(with: first.content)
        let candidates = fencePrefixes(common: common, list: listWidth(of: firstLine, depth: quoteDepth(of: common)))
        let build = { (prefix: String) -> CodeBlockBuild in
            let opening = prefix + fence + newline
            let edit = TextEdit(
                range: range, replacement: opening + body + newline + prefix + fence,
                selection: NSRange(location: start + (opening as NSString).length, length: (body as NSString).length))
            let close = start + (opening as NSString).length + (body as NSString).length + (newline as NSString).length
            return CodeBlockBuild(
                edit: edit, openOffset: start + (prefix as NSString).length,
                closeOffset: close + (prefix as NSString).length)
        }
        let firstIndex = CodeLines.lineIndex(of: start, in: text)
        return CodeBlockPlan(
            candidates: candidates, build: build, keptBefore: firstIndex, oldFirstLineAfter: firstIndex + lines.count)
    }

    private static func caretPlan(in text: NSString, _ caret: Int) -> CodeBlockPlan? {
        let parts = text.lineParts(at: caret)
        let newline = firstTerminator(in: text)
        let fence = "```"
        let beforeCaret = text.substring(
            with: NSRange(location: parts.content.location, length: caret - parts.content.location))
        let own = String(beforeCaret.prefix { $0 == " " || $0 == "\t" || $0 == ">" })
        // Only indent and quote in front of the caret: the block starts on this line and the prefix is made anew.
        let startsBlock = own.utf16.count == beforeCaret.utf16.count
        let restOfLine = parts.content.location + parts.content.length - caret
        let line = text.substring(with: parts.content)
        let list = startsBlock ? nil : listWidth(of: line, depth: quoteDepth(of: own))
        let candidates = fencePrefixes(common: own, list: list)
        let rangeStart = startsBlock ? parts.content.location : caret
        let rangeLength = startsBlock ? (beforeCaret as NSString).length : 0
        let build = { (prefix: String) -> CodeBlockBuild in
            let lead = startsBlock ? prefix : newline + prefix
            let inner = fence + newline + prefix
            let replacement = lead + inner + newline + prefix + fence + (restOfLine > 0 ? newline + prefix : "")
            let open = rangeStart + (lead as NSString).length
            let caretAfter = open + ((inner as NSString).length)
            let edit = TextEdit(
                range: NSRange(location: rangeStart, length: rangeLength), replacement: replacement,
                selection: NSRange(location: caretAfter, length: 0))
            return CodeBlockBuild(
                edit: edit, openOffset: open,
                closeOffset: caretAfter + (newline as NSString).length + (prefix as NSString).length)
        }
        let index = CodeLines.lineIndex(of: parts.content.location, in: text)
        return CodeBlockPlan(
            candidates: candidates, build: build, keptBefore: index, tailSkip: restOfLine > 0 ? 1 : 0,
            oldFirstLineAfter: restOfLine > 0 ? index : index + 1)
    }

    // MARK: Prefixes

    private static func quoteDepth(of prefix: String) -> Int { prefix.filter { $0 == ">" }.count }

    /// The columns from the quote markers to the content of a list item at the start of `line` (its indent and its
    /// marker), when the item is in `depth` quotes.
    private static func listWidth(of line: String, depth: Int) -> Int? {
        guard let item = ListLine.parse(line), quoteDepth(of: item.prefix) == depth else { return nil }
        let marker = item.nextMarker.utf16.count - (item.checkbox != nil ? 4 : 0)
        return item.indentLength + marker
    }

    /// Candidates for the prefix of the fence lines, the preferred first: the quotes and the indent of the lines
    /// (the width of the item for a list item, a fence is indented at most three columns relative to its container),
    /// then fewer quotes and other indents. `MarkdownKit` decides which one holds.
    static func fencePrefixes(common: String, list: Int?) -> [String] {
        var depth = 0
        var columns = 0
        for character in common {
            if character == ">" {
                depth += 1
                columns = 0
            } else if character == " " {
                columns += 1
            } else if character == "\t" {
                columns += 4
            }
        }
        // The space after the last `>` belongs to the marker.
        let indent = depth > 0 ? max(0, columns - 1) : columns
        var widths: [Int] = []
        for width in [list, indent <= 8 ? indent : nil, min(indent, 3), 3, 2, 1, 0, 4, 5, 6, 7, 8] {
            if let width, !widths.contains(width) { widths.append(width) }
        }
        var result: [String] = []
        for quotes in stride(from: depth, through: 0, by: -1) {
            for width in widths {
                result.append(String(repeating: "> ", count: quotes) + String(repeating: " ", count: width))
            }
        }
        return Array(result.prefix(24))
    }

    /// The indent and quote markers (`[ \t>]*`) that every line starts with.
    private static func commonPrefix(of lines: [String]) -> String {
        let prefixes = lines.map { String($0.prefix { $0 == " " || $0 == "\t" || $0 == ">" }) }
        guard var common = prefixes.first else { return "" }
        for prefix in prefixes.dropFirst() {
            common = String(zip(common, prefix).prefix { $0 == $1 }.map(\.0))
        }
        return common
    }

    /// One more than the longest run of backticks that starts a line of `body` (after its indent and quote
    /// markers), at least three.
    private static func fenceLength(around body: String) -> Int {
        var longest = 2
        // `components(separatedBy:)` knows `\r\n` as one line end (a Swift `Character` split would not).
        for line in body.components(separatedBy: .newlines) {
            let run = line.drop { $0 == " " || $0 == "\t" || $0 == ">" }.prefix { $0 == "`" }.count
            longest = max(longest, run)
        }
        return longest + 1
    }

    /// The line terminator the text uses (the first one found), `\n` when it has none.
    static func firstTerminator(in text: NSString) -> String {
        let parts = text.lineParts(at: 0)
        let range = NSRange(location: parts.content.length, length: parts.full.length - parts.content.length)
        let terminator = text.substring(with: range)
        return terminator.isEmpty ? "\n" : terminator
    }

    // MARK: Check

    /// Whether the new text has one closed block from the opening to the closing fence that holds every line
    /// between them, and every other line is read as before.
    private static func isClean(
        _ new: CodeLines, old: CodeLines, built: CodeBlockBuild, plan: CodeBlockPlan
    ) -> Bool {
        let open = new.lineIndex(ofOffset: built.openOffset)
        let close = new.lineIndex(ofOffset: built.closeOffset)
        guard open < close, close < new.isCode.count, new.fenceLines.contains(open), new.fenceLines.contains(close),
            (open...close).allSatisfy({ new.isCode[$0] })
        else { return false }
        // Every line outside the block is read as before: the block-level constructs (comment, math, frontmatter,
        // quote, table, heading, code, ...) that cover it are the same, not only the code. A selection that holds
        // the opening `%%` of a comment without the closing one would turn the comment into text.
        for index in 0..<min(plan.keptBefore, open) where !same(old, index, new, index) { return false }
        let oldStart = plan.oldFirstLineAfter + plan.tailSkip
        let newStart = close + 1 + plan.tailSkip
        guard old.blocks.count - oldStart == new.blocks.count - newStart else { return false }
        for offset in 0..<max(0, new.blocks.count - newStart)
        where !same(old, oldStart + offset, new, newStart + offset) {
            return false
        }
        return true
    }

    static func same(_ old: CodeLines, _ oldIndex: Int, _ new: CodeLines, _ newIndex: Int) -> Bool {
        guard oldIndex < old.blocks.count, newIndex < new.blocks.count else { return false }
        return old.blocks[oldIndex] == new.blocks[newIndex]
    }
}

/// Which lines of a text `MarkdownKit` reads as lines of a fenced code block, and which carry a fence.
struct CodeLines {
    private(set) var starts: [Int] = []
    private(set) var isCode: [Bool] = []
    private(set) var fenceLines: Set<Int> = []
    /// The lines that hold the checkbox of a task.
    private(set) var checkboxLines: Set<Int> = []
    /// The block-level kinds of tokens that cover each line (a comment or a math block over several lines
    /// covers all of them).
    private(set) var blocks: [Set<TokenKind>] = []

    init(_ text: NSString, tokenize: Bool = true) {
        var location = 0
        while location < text.length {
            starts.append(location)
            location = NSMaxRange(text.lineRange(for: NSRange(location: location, length: 0)))
        }
        // A last, empty line after a final line break (and the only line of an empty text).
        let last = text.length > 0 ? text.character(at: text.length - 1) : 0x0A
        if last == 0x0A || last == 0x0D { starts.append(text.length) }
        isCode = Array(repeating: false, count: starts.count)
        blocks = Array(repeating: [], count: starts.count)
        guard tokenize else { return }
        for token in MarkdownTokenizer(text as String).tokens {
            switch token.kind {
            case .codeBlock: isCode[lineIndex(ofOffset: token.range.lowerBound)] = true
            case .codeFence: fenceLines.insert(lineIndex(ofOffset: token.range.lowerBound))
            case .taskCheckbox: checkboxLines.insert(lineIndex(ofOffset: token.range.lowerBound))
            default: break
            }
            guard CodeLines.isBlockLevel(token.kind) else { continue }
            let first = lineIndex(ofOffset: token.range.lowerBound)
            let last = lineIndex(ofOffset: max(token.range.lowerBound, token.range.upperBound - 1))
            for line in first...last { blocks[line].insert(token.kind) }
        }
    }

    /// The tokens that say how whole lines are read (not the inline ones inside a line).
    private static func isBlockLevel(_ kind: TokenKind) -> Bool {
        switch kind {
        case .frontmatter, .frontmatterDelimiter, .heading, .codeBlock, .codeFence, .indentedCode, .quote,
            .callout, .tableHeader, .tableDelimiter, .tableRow, .mathBlock, .thematicBreak, .toc, .comment:
            true
        default: false
        }
    }

    func lineIndex(ofOffset offset: Int) -> Int {
        var low = 0
        var high = starts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= offset { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// The index of the line that holds `offset` in `text`.
    static func lineIndex(of offset: Int, in text: NSString) -> Int {
        CodeLines(text, tokenize: false).lineIndex(ofOffset: offset)
    }
}
