import Foundation

/// A change of the text that the editor applies in one step: `range` (UTF-16 offsets) is replaced with
/// `replacement` and the selection becomes `selection` (offsets in the new text).
public struct TextEdit: Sendable, Equatable {
    public var range: NSRange
    public var replacement: String
    public var selection: NSRange

    public init(range: NSRange, replacement: String, selection: NSRange) {
        self.range = range
        self.replacement = replacement
        self.selection = selection
    }

    /// A key that was handled by only moving the selection.
    public static func moveSelection(to selection: NSRange) -> TextEdit {
        TextEdit(range: NSRange(location: selection.location, length: 0), replacement: "", selection: selection)
    }

    /// The one edit that turns `old` into `new`: what lies between their common start and common end is replaced.
    /// Used when another part of the app (`TasksKit`, a view) computes the whole new text, so the undo stack, the
    /// caret and the highlighting only deal with what really changed. `selection` is the selection afterwards.
    public static func replacing(_ old: String, with new: String, selection: NSRange) -> TextEdit {
        let old = old as NSString
        let new = new as NSString
        let limit = min(old.length, new.length)
        var head = 0
        while head < limit, old.character(at: head) == new.character(at: head) { head += 1 }
        var tail = 0
        func sameFromEnd(_ offset: Int) -> Bool {
            old.character(at: old.length - 1 - offset) == new.character(at: new.length - 1 - offset)
        }
        while tail < limit - head, sameFromEnd(tail) { tail += 1 }
        // Do not cut a surrogate pair in the middle.
        func isLow(_ unit: unichar) -> Bool { (0xDC00...0xDFFF).contains(unit) }
        if head > 0, head < new.length, isLow(new.character(at: head)) { head -= 1 }
        if tail > 0, tail < new.length, isLow(new.character(at: new.length - tail)) { tail -= 1 }
        return TextEdit(
            range: NSRange(location: head, length: old.length - head - tail),
            replacement: new.substring(with: NSRange(location: head, length: new.length - head - tail)),
            selection: selection)
    }

    /// The text after the edit.
    public func applying(to text: String) -> String {
        (text as NSString).replacingCharacters(in: range, with: replacement)
    }

    /// Where `position` of the old text is after the edit.
    public func map(_ position: Int) -> Int {
        let newLength = (replacement as NSString).length
        if position <= range.location { return position }
        if position >= range.location + range.length { return position - range.length + newLength }
        return range.location + min(position - range.location, newLength)
    }
}

/// What the line around the caret is, from the tokens of `MarkdownKit`. Only plain lines get list and pair
/// behavior; code and frontmatter are left alone.
public enum LineKind: Sendable, Equatable {
    case plain
    case code
    case frontmatter
    case table
}

/// What the commands need to know besides the text and the selection.
public struct EditorContext: Sendable, Equatable {
    public var lineKind: LineKind
    /// Today as `YYYY-MM-DD`, for `done:` of a completed task.
    public var today: String
    /// An URL on the pasteboard, for `⇧⌘K`.
    public var clipboardURL: String?
    /// The line is a row of a table and the next line is none (from the tokens of the editor): Enter and Tab
    /// there add a row. `false` also when the tokens are not settled yet.
    public var isLastTableLine: Bool

    public init(
        lineKind: LineKind = .plain, today: String = EditorContext.todayText(), clipboardURL: String? = nil,
        isLastTableLine: Bool = false
    ) {
        self.lineKind = lineKind
        self.isLastTableLine = isLastTableLine
        self.today = today
        self.clipboardURL = clipboardURL
    }

    /// `YYYY-MM-DD`. The dates in the file are Gregorian (as in `TasksKit`) in the time zone of the user, whatever
    /// calendar the user shows dates in.
    public static func todayText(_ date: Date = Date(), calendar: Calendar = .gregorianLocal) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        func pad(_ value: Int, _ width: Int) -> String {
            let digits = String(value)
            return String(repeating: "0", count: max(0, width - digits.count)) + digits
        }
        return "\(pad(parts.year ?? 1970, 4))-\(pad(parts.month ?? 1, 2))-\(pad(parts.day ?? 1, 2))"
    }
}

extension Calendar {
    /// The Gregorian calendar in the current time zone: what dates in the files are written and read with.
    public static var gregorianLocal: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }
}

extension NSString {
    /// The line around `location`: the whole line with its terminator and the part without it.
    func lineParts(at location: Int) -> (full: NSRange, content: NSRange) {
        var start = 0
        var end = 0
        var contentsEnd = 0
        getLineStart(
            &start, end: &end, contentsEnd: &contentsEnd,
            for: NSRange(location: min(max(location, 0), length), length: 0))
        return (NSRange(location: start, length: end - start), NSRange(location: start, length: contentsEnd - start))
    }
}
