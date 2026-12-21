import Foundation

/// Where the caret goes when a note opens (see ``EditorSession/placeCaret(_:)``).
public enum CaretTarget: Equatable, Sendable {
    /// The start of the 0-based line of the file (the caret line of a template). A line past the end goes to the end
    /// of the text, so the empty line after the last line break can be asked for too.
    case line(DiskLine)
    /// The very end of the text.
    case end

    /// The offset of the caret in `text`, the text of the file.
    public func offset(in text: NSString) -> Int {
        guard case .line(let line) = self else { return text.length }
        return Self.offset(ofLine: line.value, in: text)
    }

    /// The offset of the start of the 0-based `line` of `text`; the end of the text for a line past it.
    static func offset(ofLine line: Int, in text: NSString) -> Int {
        var start = 0
        var current = 0
        while current < max(0, line) {
            let next = text.range(of: "\n", range: NSRange(location: start, length: text.length - start))
            guard next.location != NSNotFound else { return text.length }
            start = next.location + 1
            current += 1
        }
        return start
    }
}
