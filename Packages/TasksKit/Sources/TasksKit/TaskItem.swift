import Foundation

/// A task: a list item with a checkbox (docs/07). Created by `TaskItem.parse(line:)` or `TaskItem.parseAll(in:)`.
///
/// The original line is kept in `source`. All edits (`setState`, `setDue`, `setPriority`, `setDone`) change only the
/// affected token and leave the rest of the line, including the line ending, unchanged.
public struct TaskItem: Sendable, Hashable {
    /// The line without its line ending, exactly as in the note.
    public private(set) var source: String
    /// The original line ending (`"\n"`, `"\r\n"`, `"\r"` or empty for the last line).
    public private(set) var lineEnding: String
    /// 0-based line number in the note (0 for `parse(line:)`).
    public internal(set) var lineNumber: Int
    /// Everything before the bullet: indentation and blockquote markers.
    public private(set) var prefix: String
    /// The bullet: `-`, `*`, `+` or a number with a period (`1.`).
    public private(set) var bullet: String
    /// Width of the indentation in columns (a tab counts as up to the next multiple of 4).
    public private(set) var indentWidth: Int
    public private(set) var state: TaskState
    /// The task text without tokens and without a trailing block ID.
    public private(set) var text: String
    public private(set) var due: TaskDue?
    public private(set) var priority: TaskPriority?
    public private(set) var recurrence: TaskRecurrence?
    /// Tags without `#`, in order of appearance.
    public private(set) var tags: [String]
    /// The `done:` date.
    public private(set) var completedOn: TaskDate?
    /// The block ID without `^` when the line ends with one.
    public private(set) var blockID: String?
    /// True when more than one valid due date is present (only the first counts, the editor warns).
    public private(set) var hasExtraDueDates: Bool

    /// Index (in `parseAll`) of the parent task for a subtask.
    public internal(set) var parentIndex: Int?
    /// Number of direct subtasks.
    public internal(set) var subtaskCount = 0
    /// Number of direct subtasks in the done state.
    public internal(set) var completedSubtaskCount = 0
    /// Indented text lines (list items without a checkbox, code, etc.) that belong to the task.
    public internal(set) var attachedText: [TaskAttachedLine] = []

    // Positions in `source`, in unicode scalar offsets.
    private var markerIndex: Int
    private var textBase: Int
    private var insertionPoint: Int
    private var dueRange: Range<Int>?
    private var priorityRange: Range<Int>?
    private var doneRange: Range<Int>?
    private var recurrenceRange: Range<Int>?
    private var tagRanges: [Range<Int>] = []
    /// Start of a `%%` comment that opens on this line and continues on the following lines.
    private var openComment: Int?
    /// The defined link labels of the note, see `ReferenceLabels`.
    private var references = ReferenceContext()

    // MARK: Parsing

    /// Parses one line. Returns nil when the line (without its line ending) is not a task or contains more than one line.
    public static func parse(line: String) -> TaskItem? {
        var scalars = Array(line.unicodeScalars)
        var ending = ""
        if scalars.last == "\n" {
            scalars.removeLast()
            ending = "\n"
            if scalars.last == "\r" {
                scalars.removeLast()
                ending = "\r\n"
            }
        } else if scalars.last == "\r" {
            scalars.removeLast()
            ending = "\r"
        }
        guard !scalars.contains("\n"), !scalars.contains("\r") else { return nil }
        return parse(scalars, ending: ending, openComment: nil)
    }

    /// `openComment` is the offset of a `%%` that is closed only on a later line (known from the document).
    static func parse(
        _ s: Scalars, ending: String, openComment: Int?, references: ReferenceContext = ReferenceContext()
    ) -> TaskItem? {
        let head = scanPrefix(s)
        guard let bulletEnd = scanBulletEnd(s, from: head.restStart) else { return nil }
        var i = bulletEnd
        guard i < s.count, isSpace(s[i]) else { return nil }
        while i < s.count, isSpace(s[i]) { i += 1 }
        guard i + 3 <= s.count, s[i] == "[", s[i + 2] == "]", let state = TaskState(marker: s[i + 1]),
            i + 3 == s.count || isSpace(s[i + 3])
        else { return nil }
        let markerIndex = i + 1
        let textBase = i + 3

        // trailing block ID
        var textEnd = s.count
        var trimmed = s.count
        while trimmed > textBase, isSpace(s[trimmed - 1]) { trimmed -= 1 }
        var blockID: String?
        var wordStart = trimmed
        while wordStart > textBase, !isSpace(s[wordStart - 1]) { wordStart -= 1 }
        let commented = openComment.map { wordStart >= $0 } ?? false
        let looksLikeID =
            trimmed - wordStart >= 2 && s[wordStart] == "^" && s[(wordStart + 1)..<trimmed].allSatisfy(isBlockIDScalar)
        if !commented, looksLikeID {
            blockID = String(String.UnicodeScalarView(s[(wordStart + 1)..<trimmed]))
            textEnd = wordStart
        }

        let tokens = scanTokens(s, from: textBase, to: textEnd, openComment: openComment, references: references.labels)
        // New tokens go before trailing whitespace, and never into a comment that runs past the end of the line.
        var insertion = openComment.map { min(textEnd, max($0, textBase)) } ?? textEnd
        while insertion > textBase, isSpace(s[insertion - 1]) { insertion -= 1 }

        var item = TaskItem(
            source: String(String.UnicodeScalarView(s)), lineEnding: ending, lineNumber: 0,
            prefix: String(String.UnicodeScalarView(s[0..<head.restStart])),
            bullet: String(String.UnicodeScalarView(s[head.restStart..<bulletEnd])),
            indentWidth: head.indentWidth, state: state,
            text: remainingText(s, from: textBase, to: textEnd, removing: tokens.ranges),
            due: tokens.due?.value, priority: tokens.priority?.value, recurrence: tokens.recurrence,
            tags: tokens.tags, completedOn: tokens.done?.value, blockID: blockID,
            hasExtraDueDates: tokens.extraDue,
            markerIndex: markerIndex, textBase: textBase, insertionPoint: insertion,
            dueRange: tokens.due?.range, priorityRange: tokens.priority?.range, doneRange: tokens.done?.range,
            recurrenceRange: tokens.recurrenceRange, openComment: openComment)
        item.attachedText = []
        item.tagRanges = tokens.tagRanges
        item.references = references
        return item
    }

    private init(
        source: String, lineEnding: String, lineNumber: Int, prefix: String, bullet: String, indentWidth: Int,
        state: TaskState, text: String, due: TaskDue?, priority: TaskPriority?, recurrence: TaskRecurrence?,
        tags: [String], completedOn: TaskDate?, blockID: String?, hasExtraDueDates: Bool,
        markerIndex: Int, textBase: Int, insertionPoint: Int,
        dueRange: Range<Int>?, priorityRange: Range<Int>?, doneRange: Range<Int>?,
        recurrenceRange: Range<Int>?, openComment: Int?
    ) {
        self.source = source
        self.lineEnding = lineEnding
        self.lineNumber = lineNumber
        self.prefix = prefix
        self.bullet = bullet
        self.indentWidth = indentWidth
        self.state = state
        self.text = text
        self.due = due
        self.priority = priority
        self.recurrence = recurrence
        self.tags = tags
        self.completedOn = completedOn
        self.blockID = blockID
        self.hasExtraDueDates = hasExtraDueDates
        self.markerIndex = markerIndex
        self.textBase = textBase
        self.insertionPoint = insertionPoint
        self.dueRange = dueRange
        self.priorityRange = priorityRange
        self.doneRange = doneRange
        self.recurrenceRange = recurrenceRange
        self.openComment = openComment
    }

    /// The line as it should be written back to the note: `source` plus the original line ending.
    public var rendered: String { source + lineEnding }

    // MARK: Editing

    /// Changes the state. Changing to `.done` adds `done:<completedOn>` unless the line already has one (or
    /// `completedOn` is nil); changing to any other state removes `done:`. Setting the current state is a no-op
    /// for the marker, so `[X]` stays `[X]`.
    public mutating func setState(_ newState: TaskState, completedOn date: TaskDate? = nil) {
        if newState != state { splice(markerIndex..<(markerIndex + 1), String(newState.marker)) }
        if newState == .done {
            if self.completedOn == nil, let date { setDone(date) }
        } else {
            setDone(nil)
        }
    }

    /// Sets, replaces or (with nil) removes the due date. A time is always written as `HH:MM`.
    public mutating func setDue(_ newDue: TaskDue?) {
        guard newDue != due else { return }
        editToken(dueRange, newDue.map { $0.description })
    }

    /// Sets, replaces or (with nil) removes the priority.
    public mutating func setPriority(_ newPriority: TaskPriority?) {
        guard newPriority != priority else { return }
        editToken(priorityRange, newPriority?.token)
    }

    /// Sets, replaces or (with nil) removes the recurrence (`every week`). A new one is written at the end of the
    /// text, like the other tokens.
    public mutating func setRecurrence(_ newRecurrence: TaskRecurrence?) {
        guard newRecurrence != recurrence else { return }
        editToken(recurrenceRange, newRecurrence.map { $0.token })
    }

    /// The UTF-16 range of the recurrence token (`every 2 weeks on mon until 2027-06-30`) in `source`, nil without
    /// one. The editor opens the recurrence editor on a click in it.
    public var recurrenceSourceRange: NSRange? {
        guard let range = recurrenceRange else { return nil }
        let scalars = Array(source.unicodeScalars)
        guard range.upperBound <= scalars.count else { return nil }
        let start = scalars[..<range.lowerBound].reduce(0) { $0 + $1.utf16.count }
        let length = scalars[range].reduce(0) { $0 + $1.utf16.count }
        return NSRange(location: start, length: length)
    }

    /// Adds `#name` at the end of the text, before a trailing block ID. Nothing changes when the line has the tag
    /// already (``TagKey``), or when the name would not be read as one tag.
    public mutating func addTag(_ name: String) {
        let bare = name.hasPrefix("#") ? String(name.dropFirst()) : name
        guard !bare.isEmpty, !bare.contains(where: \.isWhitespace), !TagKey.contains(tags, bare) else { return }
        let before = self
        splice(insertionPoint..<insertionPoint, " #" + bare)
        if tags.count != before.tags.count + 1 || !TagKey.contains(tags, bare) { self = before }
    }

    /// Removes every `#name` the grammar reads as a tag (``TagKey``); the same words inside inline code, links
    /// and the like stay.
    public mutating func removeTag(_ name: String) {
        while let index = tags.lastIndex(where: { TagKey.of($0) == TagKey.of(name) }), index < tagRanges.count {
            let before = self
            splice(removalRange(of: tagRanges[index]), "")
            if tags.count >= before.tags.count { self = before; return }
        }
    }

    /// Sets, replaces or (with nil) removes the `done:` token.
    public mutating func setDone(_ date: TaskDate?) {
        guard date != completedOn else { return }
        editToken(doneRange, date.map { "done:\($0)" })
    }

    /// Removes the trailing block ID (` ^id`) together with the whitespace before it; used for the copy of a
    /// recurring task, because a block ID must be unique in the note.
    mutating func removeBlockID() {
        guard blockID != nil else { return }
        let s = Array(source.unicodeScalars)
        var end = s.count
        while end > textBase, isSpace(s[end - 1]) { end -= 1 }
        var start = end
        while start > textBase, !isSpace(s[start - 1]) { start -= 1 }
        var lower = start
        while lower > textBase, isSpace(s[lower - 1]) { lower -= 1 }
        splice(lower..<end, "")
    }

    /// Cuts off a `%%` comment that opens on this line and is closed only on a later line (with the whitespace
    /// before it). A copy of the line must not carry the opener, or it would change which lines are comments.
    mutating func removeOpenComment() {
        guard let comment = openComment, comment >= textBase else { return }
        let s = Array(source.unicodeScalars)
        var end = min(comment, s.count)
        while end > textBase, isSpace(s[end - 1]) { end -= 1 }
        guard
            var updated = TaskItem.parse(
                Array(s[0..<end]), ending: lineEnding, openComment: nil, references: references)
        else { return }
        updated.lineNumber = lineNumber
        updated.parentIndex = parentIndex
        updated.subtaskCount = subtaskCount
        updated.completedSubtaskCount = completedSubtaskCount
        updated.attachedText = attachedText
        self = updated
    }

    /// Removes the one unmatched `%%` of the line (the last one when the line has an odd number of them), with a
    /// space before it when the marker stands between spaces. Everything else, tokens after it included, stays.
    /// Last resort for a copy of the line, see `TaskItem.completeRecurring`.
    mutating func removeUnmatchedCommentMarker() {
        var s = Array(source.unicodeScalars)
        let markers = commentMarkers(s).filter { $0 >= textBase }
        guard markers.count % 2 == 1, let marker = markers.last else { return }
        var lower = marker
        let upper = marker + 2
        if lower > textBase, isSpace(s[lower - 1]), upper == s.count || isSpace(s[upper]) { lower -= 1 }
        s.removeSubrange(lower..<upper)
        guard var updated = TaskItem.parse(s, ending: lineEnding, openComment: nil, references: references) else {
            return
        }
        updated.lineNumber = lineNumber
        updated.parentIndex = parentIndex
        updated.subtaskCount = subtaskCount
        updated.completedSubtaskCount = completedSubtaskCount
        updated.attachedText = attachedText
        self = updated
    }

    private mutating func editToken(_ range: Range<Int>?, _ replacement: String?) {
        switch (range, replacement) {
        case (let range?, let replacement?): splice(range, replacement)
        case (let range?, nil): splice(removalRange(of: range), "")
        case (nil, let replacement?): splice(insertionPoint..<insertionPoint, " " + replacement)
        case (nil, nil): break
        }
    }

    /// The range to delete so no double space is left: the whitespace before the token, or after it when the
    /// token is the first thing in the text.
    private func removalRange(of range: Range<Int>) -> Range<Int> {
        let s = Array(source.unicodeScalars)
        var lower = range.lowerBound
        var upper = range.upperBound
        let hasTextBefore = s[textBase..<lower].contains { !isSpace($0) }
        if hasTextBefore {
            while lower > textBase, isSpace(s[lower - 1]) { lower -= 1 }
        } else {
            while upper < s.count, isSpace(s[upper]) { upper += 1 }
        }
        return lower..<upper
    }

    private mutating func splice(_ range: Range<Int>, _ replacement: String) {
        var s = Array(source.unicodeScalars)
        s.replaceSubrange(range, with: replacement.unicodeScalars)
        // An edit of one token cannot make a task line stop being one; keep the old value if it ever did.
        // The edit is always before the open comment, so the comment moves by the length difference.
        let shifted = openComment.map { $0 + replacement.unicodeScalars.count - range.count }
        guard var updated = TaskItem.parse(s, ending: lineEnding, openComment: shifted, references: references) else {
            return
        }
        updated.lineNumber = lineNumber
        updated.parentIndex = parentIndex
        updated.subtaskCount = subtaskCount
        updated.completedSubtaskCount = completedSubtaskCount
        updated.attachedText = attachedText
        self = updated
    }
}

private func isBlockIDScalar(_ scalar: Unicode.Scalar) -> Bool {
    (scalar.value >= 48 && scalar.value <= 57) || (scalar.value >= 65 && scalar.value <= 90)
        || (scalar.value >= 97 && scalar.value <= 122) || scalar == "-"
}

/// Skips indentation and blockquote markers; returns where the list marker may start and the indentation width
/// (columns after the last `>` and its optional following space; a tab goes to the next multiple of 4).
func scanPrefix(_ s: Scalars) -> (restStart: Int, indentWidth: Int) {
    var i = 0
    var width = 0
    while i < s.count {
        if s[i] == " " {
            width += 1
        } else if s[i] == "\t" {
            width += 4 - width % 4
        } else if s[i] == ">" {
            width = 0
            if i + 1 < s.count, s[i + 1] == " " { i += 1 }
        } else {
            break
        }
        i += 1
    }
    return (i, width)
}

/// End of a list bullet (`-`, `*`, `+`, `12.`, `12)`) starting at `from`, or nil.
func scanBulletEnd(_ s: Scalars, from: Int) -> Int? {
    var i = from
    if i < s.count, s[i] == "-" || s[i] == "*" || s[i] == "+" { return i + 1 }
    while i < s.count, i - from < 9, s[i].value >= 48, s[i].value <= 57 { i += 1 }
    guard i > from, i < s.count, s[i] == "." || s[i] == ")" else { return nil }
    return i + 1
}

/// The number of an ordered list marker `s[from..<end]` (`12.`), nil for a bullet.
func orderedNumber(_ s: Scalars, from: Int, end: Int) -> Int? {
    guard end - from >= 2, s[from].value >= 48, s[from].value <= 57 else { return nil }
    return s[from..<(end - 1)].reduce(0) { $0 * 10 + Int($1.value - 48) }
}

/// Text between `from` and `to` without the token ranges; the whitespace around a removed token is collapsed.
private func remainingText(_ s: Scalars, from: Int, to: Int, removing ranges: [Range<Int>]) -> String {
    var parts: [Scalars] = []
    var cursor = from
    for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
        parts.append(Array(s[cursor..<range.lowerBound]))
        cursor = range.upperBound
    }
    parts.append(Array(s[cursor..<to]))
    var result = Scalars()
    for part in parts {
        var lo = 0
        var hi = part.count
        while lo < hi, isSpace(part[lo]) { lo += 1 }
        while hi > lo, isSpace(part[hi - 1]) { hi -= 1 }
        guard lo < hi else { continue }
        // A space goes between pieces only where the following piece was separated by whitespace (so a
        // punctuation mark that followed a removed token stays glued to the preceding word).
        if !result.isEmpty, lo > 0 { result.append(" ") }
        result.append(contentsOf: part[lo..<hi])
    }
    return String(String.UnicodeScalarView(result))
}
