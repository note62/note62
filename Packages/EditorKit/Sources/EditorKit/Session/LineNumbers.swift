import Foundation

/// A 0-based line of a note as its file and the index have it: a search result, a task of a view or a notification,
/// a backlink, the caret line of a template. The editor may show the note with lines the file does not have yet (the
/// stable ID it adds before the first save, docs/02), so such a line becomes an ``EditorLine`` only through the
/// ``EditorSession`` of the note (``EditorSession/editorLine(_:)-(DiskLine)``).
public struct DiskLine: Hashable, Comparable, Sendable {
    public var value: Int
    public init(_ value: Int) { self.value = value }
    public static func < (lhs: DiskLine, rhs: DiskLine) -> Bool { lhs.value < rhs.value }
}

/// A 0-based line of the text the editor has now: the caret, the outline, the preview, a link or a conflict found in
/// that text. A literal is one too (a fixed line in code or a test); a number from anywhere else has to say which it is.
public struct EditorLine: Hashable, Comparable, Sendable, ExpressibleByIntegerLiteral {
    public var value: Int
    public init(_ value: Int) { self.value = value }
    public init(integerLiteral value: Int) { self.value = value }

    /// The lines of `range` of the editor text.
    public static func lines(_ range: ClosedRange<Int>) -> ClosedRange<EditorLine> {
        EditorLine(range.lowerBound)...EditorLine(range.upperBound)
    }
    public static func < (lhs: EditorLine, rhs: EditorLine) -> Bool { lhs.value < rhs.value }
}

/// A line of a note that is still to be shown, with where it was counted.
public enum NoteLine: Hashable, Sendable {
    case disk(DiskLine)
    case editor(EditorLine)

    /// Whether the line was counted in the file.
    public var isDisk: Bool {
        if case .disk = self { return true }
        return false
    }

    /// The 0-based number, for a check that does not depend on where it was counted (the top of the note), or for a
    /// text that is the file's anyway (a note that is not open).
    public var rawValue: Int {
        switch self {
        case .disk(let line): line.value
        case .editor(let line): line.value
        }
    }
}

extension EditorSession {
    /// The line of the editor text that shows `line` of the file: the same, but moved by the lines that ``prepare`` adds
    /// before it (the stable ID the file does not have yet). A line that ``prepare`` replaces becomes the first line of
    /// the change.
    public func editorLine(_ line: DiskLine) -> EditorLine {
        guard let region = preparedRegion(), line.value >= region.line else { return EditorLine(line.value) }
        guard line.value >= region.line + region.removed else { return EditorLine(region.line) }
        return EditorLine(line.value - region.removed + region.added)
    }

    /// The line of the editor text for a line counted in the file or in the editor.
    public func editorLine(_ line: NoteLine) -> EditorLine {
        switch line {
        case .disk(let line): editorLine(line)
        case .editor(let line): line
        }
    }
}
