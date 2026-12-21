import Foundation
import MarkdownKit

/// The part of a note the editor does not show: the line of its stable ID (`note62-id`, docs/02), or the whole
/// frontmatter when the ID is all it holds. The text stays in the buffer (saving keeps it byte for byte); the layout
/// leaves these lines out and the caret does not go into them.
enum HiddenNoteID {
    static let maxLength = 600_000
    /// The hidden lines as a UTF-16 range of `text`, with the line break of the last one; nil when nothing is hidden.
    /// Only the frontmatter is parsed (it ends at its closing line), so this is cheap after every edit.
    static func range(in text: NSString) -> NSRange? {
        guard let lines = frontmatterLines(of: text), let closing = lines.last else { return nil }
        let prefix = text.substring(to: NSMaxRange(closing))
        guard prefix.contains(Frontmatter.noteIDKey),
            let hidden = MarkdownDocument(prefix).frontmatter?.hiddenNoteIDLines,
            hidden.upperBound < lines.count
        else { return nil }
        let lower = lines[hidden.lowerBound].location
        return NSRange(location: lower, length: NSMaxRange(lines[hidden.upperBound]) - lower)
    }

    /// Where a caret that would land in `hidden` goes instead: before the hidden lines (the end of the line above)
    /// when it moves backwards and there is a line above, else after them. A selection of some length is left as
    /// it is (select all, copy).
    static func adjusted(_ selection: NSRange, from old: NSRange, hidden: NSRange) -> NSRange {
        guard selection.length == 0, selection.location >= hidden.location, selection.location < NSMaxRange(hidden)
        else { return selection }
        if selection.location < old.location, hidden.location > 0 {
            // The editor has `\n` line breaks only (docs/03): the line above ends one unit before.
            return NSRange(location: hidden.location - 1, length: 0)
        }
        return NSRange(location: NSMaxRange(hidden), length: 0)
    }

    /// The lines (with their breaks: `\n`, `\r\n` or `\r`, as MarkdownKit counts them) from the start through the
    /// closing line of the frontmatter; nil when the note does not start with `---`.
    private static func frontmatterLines(of text: NSString) -> [NSRange]? {
        let bom = text.length > 0 && text.character(at: 0) == 0xFEFF ? 1 : 0
        guard text.length >= bom + 3, text.substring(with: NSRange(location: bom, length: 3)) == "---" else {
            return nil
        }
        var lines: [NSRange] = []
        var start = 0
        // A frontmatter larger than MarkdownKit reads (512 KB) has no valid ID: a long note that only starts with
        // `---` is not read to its end after every edit.
        while start < min(text.length, maxLength) {
            var end = start
            while end < text.length, text.character(at: end) != 0x0A, text.character(at: end) != 0x0D { end += 1 }
            let content = NSRange(location: start, length: end - start)
            var next = end
            if next < text.length {
                let crlf =
                    text.character(at: next) == 0x0D && next + 1 < text.length
                    && text.character(at: next + 1) == 0x0A
                next += crlf ? 2 : 1
            }
            lines.append(NSRange(location: start, length: next - start))
            if lines.count > 1, isClosing(text.substring(with: content)) { return lines }
            start = next
        }
        return nil
    }

    /// `---` or `...` with only spaces or tabs after it.
    private static func isClosing(_ line: String) -> Bool {
        guard line.hasPrefix("---") || line.hasPrefix("...") else { return false }
        return line.dropFirst(3).allSatisfy { $0 == " " || $0 == "\t" }
    }
}
