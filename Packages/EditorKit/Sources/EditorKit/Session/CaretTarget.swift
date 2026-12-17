import Foundation

/// Where the caret goes when a note opens (see ``EditorSession/placeCaret(_:)``).
public enum CaretTarget: Equatable, Sendable {
    /// The start of the 0-based line. A line past the end goes to the end of the text, so the empty line after
    /// the last line break can be asked for too.
    case line(Int)
    /// The very end of the text.
    case end

    /// The offset of the caret in `text`.
    public func offset(in text: NSString) -> Int {
        guard case .line(let line) = self else { return text.length }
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
