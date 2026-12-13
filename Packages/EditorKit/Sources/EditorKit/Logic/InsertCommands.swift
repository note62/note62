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

    /// Characters after which a trigger (`#`, `@`) starts a word without a space in front of it.
    private static let openers: Set<UInt16> = Set("([{\"'".utf16)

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
            if !isSpace, !openers.contains(previous) { insert = " " + trigger }
        }
        return TextEdit(
            range: NSRange(location: selection.location, length: 0), replacement: insert,
            selection: NSRange(location: selection.location + (insert as NSString).length, length: 0))
    }

    /// `opening` is `[[` or `![[`. Without a selection the pair is inserted with the caret inside; a selection is
    /// wrapped and the caret goes after it.
    static func insertBrackets(
        _ opening: String, in text: NSString, selection: NSRange, context: EditorContext
    ) -> TextEdit? {
        guard context.lineKind == .plain || context.lineKind == .table else { return nil }
        let width = (opening as NSString).length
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

    // MARK: Code block

    /// Fences the lines of the selection, or opens an empty block at the caret (on its own lines) with the
    /// caret inside. Not inside code or frontmatter.
    static func insertCodeBlock(in text: NSString, selection: NSRange, context: EditorContext) -> TextEdit? {
        guard context.lineKind == .plain else { return nil }
        let newline = firstTerminator(in: text)
        let fence = "```"
        if selection.length > 0 {
            let lines = lineRanges(in: text, selection: selection)
            guard let first = lines.first, let last = lines.last else { return nil }
            let start = first.content.location
            let end = last.content.location + last.content.length
            let range = NSRange(location: start, length: end - start)
            let body = text.substring(with: range)
            let replacement = fence + newline + body + newline + fence
            let caret = start + (fence as NSString).length + (newline as NSString).length
            return TextEdit(
                range: range, replacement: replacement,
                selection: NSRange(location: caret, length: (body as NSString).length))
        }
        let parts = text.lineParts(at: selection.location)
        let atLineStart = selection.location == parts.content.location
        let restOfLine = parts.content.location + parts.content.length - selection.location
        let head = atLineStart ? "" : newline
        let replacement = head + fence + newline + newline + fence + (restOfLine > 0 ? newline : "")
        let caret =
            selection.location + (head as NSString).length + (fence as NSString).length + (newline as NSString).length
        return TextEdit(
            range: NSRange(location: selection.location, length: 0), replacement: replacement,
            selection: NSRange(location: caret, length: 0))
    }

    /// The line terminator the text uses (the first one found), `\n` when it has none.
    private static func firstTerminator(in text: NSString) -> String {
        let parts = text.lineParts(at: 0)
        let range = NSRange(location: parts.content.length, length: parts.full.length - parts.content.length)
        let terminator = text.substring(with: range)
        return terminator.isEmpty ? "\n" : terminator
    }
}
