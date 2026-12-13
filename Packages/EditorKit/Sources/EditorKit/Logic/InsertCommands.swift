import Foundation

/// The commands behind the buttons of the bar above the iOS keyboard (docs/03, docs/09). They only insert
/// text; what follows (completion after `[[`, `#`, `@`) is the job of the completion UI.
extension EditorCommands {
    /// The edit of the commands of the bar above the iOS keyboard.
    static func insertion(
        _ command: EditorCommand, in text: NSString, selection: NSRange, context: EditorContext
    ) -> TextEdit? {
        switch command {
        case .insertTag: insertTrigger("#", in: text, selection: selection, context: context)
        case .insertDate: insertTrigger("@", in: text, selection: selection, context: context)
        case .insertWikiLink: insertBrackets("[[", in: text, selection: selection, context: context)
        case .insertEmbed: insertBrackets("![[", in: text, selection: selection, context: context)
        case .insertTask: insertTask(in: text, selection: selection, context: context)
        case .insertCodeBlock: insertCodeBlock(in: text, selection: selection, context: context)
        default: nil
        }
    }

    /// Characters after which a trigger (`#`, `@`) starts a word without a space in front of it: whitespace is
    /// handled apart; these are brackets, quotes and the markers of inline formatting.
    private static let openers: Set<UInt16> = Set("([{\"'*_~=`".utf16)

    /// Inserts `trigger` at the start of the selection; the selected text stays. A space is put in front of it
    /// when it would otherwise stick to a word (a tag or a date starts a word). Only in plain text.
    static func insertTrigger(
        _ trigger: String, in text: NSString, selection: NSRange, context: EditorContext
    ) -> TextEdit? {
        guard context.lineKind == .plain || context.lineKind == .table else { return nil }
        var insert = trigger
        if selection.location > 0 {
            let previous = text.character(at: selection.location - 1)
            let isSpace = previous == 0x20 || previous == 0x09 || previous == 0x0A || previous == 0x0D
            if !isSpace, !openers.contains(previous), !continuesHeading(trigger, in: text, at: selection.location) {
                insert = " " + trigger
            }
        }
        return TextEdit(
            range: NSRange(location: selection.location, length: 0), replacement: insert,
            selection: NSRange(location: selection.location + (insert as NSString).length, length: 0))
    }

    /// `#` right after the `#` of a heading marker (only indent, quote markers and `#` in front of it on the
    /// line) makes the next level: no space in between.
    private static func continuesHeading(_ trigger: String, in text: NSString, at location: Int) -> Bool {
        guard trigger == "#" else { return false }
        let lineStart = text.lineParts(at: location).content.location
        let before = Array(text.substring(with: NSRange(location: lineStart, length: location - lineStart)).utf16)
        return before.last == 0x23 && before.allSatisfy { [0x20, 0x09, 0x3E, 0x23].contains($0) }
    }

    /// `opening` is `[[` or `![[`. Without a selection the pair is inserted with the caret inside; a selection is
    /// wrapped and the caret goes after it.
    static func insertBrackets(
        _ opening: String, in text: NSString, selection: NSRange, context: EditorContext
    ) -> TextEdit? {
        guard context.lineKind == .plain || context.lineKind == .table else { return nil }
        let width = (opening as NSString).length
        // A link cannot span lines: the platform inserts the literal text instead. The selected text is looked at,
        // not the lines it touches: a selection that ends with its line break touches only one line.
        if selection.length > 0, text.substring(with: selection).rangeOfCharacter(from: .newlines) != nil {
            return nil
        }
        if selection.length == 0 {
            return TextEdit(
                range: selection, replacement: opening + "]]",
                selection: NSRange(location: selection.location + width, length: 0))
        }
        let replacement = opening + text.substring(with: selection) + "]]"
        return TextEdit(
            range: selection, replacement: replacement,
            selection: NSRange(location: selection.location + (replacement as NSString).length, length: 0))
    }

    // MARK: Task

    /// Every line of the selection that is not a task becomes one: a list item gets the checkbox, another line
    /// gets `- [ ] ` after its indent and quote markers. Lines that already are tasks stay. `nil` when there is
    /// nothing to change.
    static func insertTask(in text: NSString, selection: NSRange, context: EditorContext) -> TextEdit? {
        guard context.lineKind == .plain else { return nil }
        var replacements: [Replacement] = []
        for parts in lineRanges(in: text, selection: selection) {
            let line = text.substring(with: parts.content)
            let start = parts.content.location
            // Blank lines of a selection stay blank; the caret on a blank line makes a task of it.
            if selection.length > 0, isBlankOrQuoteOnly(line) { continue }
            if let item = ListLine.parse(line) {
                guard item.checkbox == nil else { continue }
                replacements.append(
                    Replacement(range: NSRange(location: start + item.contentStart, length: 0), text: "[ ] "))
            } else {
                let units = Array(line.utf16)
                var index = 0
                while index < units.count, [0x20, 0x09, 0x3E].contains(units[index]) { index += 1 }
                replacements.append(Replacement(range: NSRange(location: start + index, length: 0), text: "- [ ] "))
            }
        }
        return combined(replacements, in: text, selection: selection)
    }

    /// Nothing but whitespace and quote markers.
    private static func isBlankOrQuoteOnly(_ line: String) -> Bool {
        line.utf16.allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x3E }
    }

    // MARK: Code block

    /// Fences the lines of the selection, or opens an empty block at the caret (on its own lines) with the
    /// caret inside. Not inside code or frontmatter.
    static func insertCodeBlock(in text: NSString, selection: NSRange, context: EditorContext) -> TextEdit? {
        guard context.lineKind == .plain else { return nil }
        let newline = firstTerminator(in: text)
        if selection.length > 0 {
            let lines = lineRanges(in: text, selection: selection)
            guard let first = lines.first, let last = lines.last else { return nil }
            let start = first.content.location
            let range = NSRange(location: start, length: last.content.location + last.content.length - start)
            let body = text.substring(with: range)
            // The fences take the indent and the quote markers that all the lines share (a fence in a quote
            // closes where a line leaves it, so a prefix of the first line alone could leave a fence open); they
            // are longer than any fence inside the lines.
            let prefix = commonPrefix(of: lines.map { text.substring(with: $0.content) })
            let fence = String(repeating: "`", count: fenceLength(around: body))
            let opening = prefix + fence + newline
            return TextEdit(
                range: range, replacement: opening + body + newline + prefix + fence,
                selection: NSRange(location: start + (opening as NSString).length, length: (body as NSString).length))
        }
        let fence = "```"
        let parts = text.lineParts(at: selection.location)
        // The lines of the block continue the indent and the quote of the line.
        let beforeCaret = text.substring(
            with: NSRange(location: parts.content.location, length: selection.location - parts.content.location))
        let prefix = String(beforeCaret.prefix { $0 == " " || $0 == "\t" || $0 == ">" })
        let startsBlock = prefix.utf16.count == beforeCaret.utf16.count
        let restOfLine = parts.content.location + parts.content.length - selection.location
        let head = startsBlock ? "" : newline + prefix
        let inner = fence + newline + prefix
        let replacement = head + inner + newline + prefix + fence + (restOfLine > 0 ? newline + prefix : "")
        return TextEdit(
            range: NSRange(location: selection.location, length: 0), replacement: replacement,
            selection: NSRange(location: selection.location + ((head + inner) as NSString).length, length: 0))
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
    private static func firstTerminator(in text: NSString) -> String {
        let parts = text.lineParts(at: 0)
        let range = NSRange(location: parts.content.length, length: parts.full.length - parts.content.length)
        let terminator = text.substring(with: range)
        return terminator.isEmpty ? "\n" : terminator
    }
}
