import Foundation
import TasksKit

/// Applies a ``TaskChange`` to the task of a note. State, due date and priority are changed by `TasksKit`
/// (`TaskItem.edit`, `completeRecurring`); only the lane tags of a tag board are edited here, as text of the
/// line, and the result is read again to check that nothing but the tags changed.
enum TaskLineEditor {
    static func apply(
        _ change: TaskChange, line requested: Int, expectedSource: String, path: String, to text: String
    ) throws -> String {
        let tasks = TaskItem.parseAll(in: text)
        let line = try locate(tasks, line: requested, source: expectedSource, path: path)
        guard let task = tasks.first(where: { $0.lineNumber == line }) else {
            throw ViewEditError.taskNotFound(path: path, line: requested)
        }
        switch change {
        case .setState(let state, let today):
            let finishes = task.state == .open || task.state == .inProgress || task.state == .postponed
            let completion = TaskItem.completeRecurring(in: text, line: line, today: today)
            if state == .done, finishes, task.recurrence != nil, let completion {
                return completion.text
            }
            if task.state == state { return text }
            // Reopening a done repeating task takes back its completion, the next occurrence included.
            let reopened = TaskItem.reopenRecurring(in: text, line: line, to: state, today: today)
            if let reopened { return reopened }
            return try edited(text, line, path) { $0.setState(state, completedOn: today) }
        case .setDue(let due):
            return try edited(text, line, path) { $0.setDue(due) }
        case .setPriority(let priority):
            return try edited(text, line, path) { $0.setPriority(priority) }
        case .setRecurrence(let recurrence):
            return try edited(text, line, path) { $0.setRecurrence(recurrence) }
        case .setSchedule(let due, let recurrence):
            return try edited(text, line, path) {
                $0.setDue(due)
                $0.setRecurrence(recurrence)
            }
        case .setText(let replacement):
            return try setText(replacement, task: task, line: line, path: path, document: text)
        case .setLaneTag(let lanes, let tag):
            return try setLaneTag((lanes, tag), task: task, line: line, path: path, text: text)
        }
    }

    private static func edited(
        _ text: String, _ line: Int, _ path: String, _ body: (inout TaskItem) -> Void
    ) throws -> String {
        guard let result = TaskItem.edit(in: text, line: line, body) else {
            throw ViewEditError.taskNotFound(path: path, line: line)
        }
        return result
    }

    /// The line of the task: the requested one if it still holds that task, else the one line of the note with the
    /// same text.
    private static func locate(_ tasks: [TaskItem], line: Int, source: String, path: String) throws -> Int {
        if let task = tasks.first(where: { $0.lineNumber == line }), task.source == source { return line }
        let same = tasks.filter { $0.source == source }
        if same.count == 1 { return same[0].lineNumber }
        if same.isEmpty, !tasks.contains(where: { $0.lineNumber == line }) {
            throw ViewEditError.taskNotFound(path: path, line: line)
        }
        throw ViewEditError.stale("\(path):\(line + 1)")
    }

    // MARK: Text

    /// Replaces the text of the task in its line. The text is found in the line as it is (it is one run of the
    /// line unless a token stands in the middle of it, which is refused), and the line is read again: only the
    /// text may differ, so a new text that holds a token of its own (`@2026-12-31`, `!!`) or a line break is
    /// refused too. Tags are the exception: `#tag` in the new text adds a tag (the text of a task has none).
    private static func setText(
        _ replacement: String, task: TaskItem, line: Int, path: String, document: String
    ) throws -> String {
        let new = replacement.trimmingCharacters(in: .whitespaces)
        let place = "\(path):\(line + 1)"
        guard !new.isEmpty, !new.contains(where: \.isNewline) else {
            throw ViewEditError.taskEditFailed("\(place): the text of a task is one line and not empty")
        }
        if new == task.text { return document }
        let source = task.source
        // The text starts behind the checkbox `[x]`, which follows the prefix and the bullet.
        let lead = task.prefix.unicodeScalars.count + task.bullet.unicodeScalars.count
        let scalars = Array(source.unicodeScalars)
        guard let box = scalars[min(lead, scalars.count)...].firstIndex(of: "["), box + 3 <= scalars.count else {
            throw ViewEditError.taskEditFailed("\(place): cannot find the text")
        }
        let tail = String(String.UnicodeScalarView(scalars[(box + 3)...]))
        let head = String(String.UnicodeScalarView(scalars[...(box + 2)]))
        var lines = TextLines.split(document)
        guard line < lines.count else { throw ViewEditError.taskNotFound(path: path, line: line) }

        // The text may also stand inside a token before it (`@2026-12-12 12`, `#a a`): every place where it is found
        // is tried, and the first one after which the line reads as the same task with the new text wins.
        if task.text.isEmpty {
            // A task that only holds tokens (`- [ ] @2026-12-12`) has no text to replace: the new one is inserted
            // at the first place where the line still reads as the same task (before, between or after the tokens).
            var position = tail.startIndex
            while true {
                let before = tail[..<position]
                let after = tail[position...]
                let gapBefore = before.last.map { !$0.isWhitespace } ?? false
                let gapAfter = after.first.map { !$0.isWhitespace } ?? false
                lines[line].content = head + before + (gapBefore ? " " : "") + new + (gapAfter ? " " : "") + after
                let result = TextLines.join(lines)
                if isOnlyTheText(new, changedFrom: task, line: line, document: document, result: result) {
                    return result
                }
                guard position < tail.endIndex else { break }
                position = tail.index(after: position)
            }
            throw ViewEditError.taskEditFailed("\(place): cannot change the text")
        }
        var found = false
        var searchFrom = tail.startIndex
        while let range = tail.range(of: task.text, range: searchFrom..<tail.endIndex) {
            found = true
            var changed = tail
            changed.replaceSubrange(range, with: new)
            lines[line].content = head + changed
            let result = TextLines.join(lines)
            if isOnlyTheText(new, changedFrom: task, line: line, document: document, result: result) { return result }
            searchFrom = tail.index(after: range.lowerBound)
        }
        if !found { throw ViewEditError.taskEditFailed("\(place): a token stands in the middle of the text") }
        throw ViewEditError.taskEditFailed("\(place): cannot change the text")
    }

    /// Whether `result` holds the same task as `task` with the new text and nothing else changed. A tag written in
    /// the new text is a tag of the task (`TaskItem.text` has no tags).
    private static func isOnlyTheText(
        _ new: String, changedFrom task: TaskItem, line: Int, document: String, result: String
    ) -> Bool {
        let before = TaskItem.parseAll(in: document)
        let after = TaskItem.parseAll(in: result)
        guard let written = TaskItem.parse(line: "- [ ] " + new),
            let now = after.first(where: { $0.lineNumber == line })
        else { return false }
        return now.text == written.text && Set(now.tags) == Set(task.tags).union(written.tags)
            && now.state == task.state && now.due == task.due && now.priority == task.priority
            && now.recurrence == task.recurrence && now.completedOn == task.completedOn && now.blockID == task.blockID
            && after.count == before.count
    }

    // MARK: Lane tags

    private static func fold(_ text: String) -> String { text.precomposedStringWithCanonicalMapping.lowercased() }

    private static func setLaneTag(
        _ lane: (lanes: [String], tag: String?), task: TaskItem, line: Int, path: String, text: String
    ) throws -> String {
        let (lanes, tag) = lane
        let laneKeys = Set(lanes.map(fold))
        let target = tag.map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }
        let targetKey = target.map(fold)
        let remove = task.tags.filter { laneKeys.contains(fold($0)) && fold($0) != targetKey }
        let has = task.tags.contains { fold($0) == targetKey }
        let add = has ? nil : target
        if remove.isEmpty, add == nil { return text }

        var source = task.source
        for name in remove { source = try removeTag(name, from: source, path: path, line: line) }
        if let add { source = insertTag(add, into: source, blockID: task.blockID) }

        var lines = TextLines.split(text)
        guard line < lines.count else { throw ViewEditError.taskNotFound(path: path, line: line) }
        lines[line].content = source
        let result = TextLines.join(lines)

        // Read again: the same task with the tags changed and nothing else.
        var expectedTags = task.tags.filter { name in !remove.contains(name) }
        if let add { expectedTags.append(add.precomposedStringWithCanonicalMapping) }
        guard let now = TaskItem.parseAll(in: result).first(where: { $0.lineNumber == line }),
            now.tags == expectedTags, now.state == task.state, now.due == task.due, now.priority == task.priority,
            now.recurrence == task.recurrence, now.completedOn == task.completedOn, now.blockID == task.blockID,
            TaskItem.parseAll(in: result).count == TaskItem.parseAll(in: text).count
        else { throw ViewEditError.taskEditFailed("\(path):\(line + 1): cannot change the tag") }
        return result
    }

    private static func isTagScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber: true
        default: scalar.properties.isAlphabetic || scalar == "-" || scalar == "_" || scalar == "/"
        }
    }

    /// Removes the first `#name` that is a tag of the task (a word of its own that TasksKit reads as a tag, so not
    /// one in inline code, a link or a comment) together with the space before it.
    private static func removeTag(_ name: String, from source: String, path: String, line: Int) throws -> String {
        let scalars = Array(source.unicodeScalars)
        let wanted = name.precomposedStringWithCanonicalMapping
        let tagsBefore = TaskItem.parse(line: source)?.tags ?? []
        var expected = tagsBefore
        if let first = expected.firstIndex(of: wanted) { expected.remove(at: first) }
        var index = 0
        while index < scalars.count {
            // TasksKit reads tags in NFC, so the name is compared with the source span in NFC, but the span of
            // the source (decomposed or not) is what is removed.
            guard scalars[index] == "#" else {
                index += 1
                continue
            }
            var end = index + 1
            while end < scalars.count, isTagScalar(scalars[end]) { end += 1 }
            let startsWord = index == 0 || scalars[index - 1].properties.isWhitespace
            let written = String(String.UnicodeScalarView(scalars[(index + 1)..<end]))
            if startsWord, written.precomposedStringWithCanonicalMapping == wanted {
                var start = index
                while start > 0, scalars[start - 1].properties.isWhitespace { start -= 1 }
                var result = scalars
                result.removeSubrange(start..<end)
                let candidate = String(String.UnicodeScalarView(result))
                // Only the span that the scanner reads as a tag: taking it out leaves one tag less.
                if TaskItem.parse(line: candidate)?.tags == expected { return candidate }
            }
            index = end
        }
        throw ViewEditError.taskEditFailed("\(path):\(line + 1): the tag #\(name) is not a word of the line")
    }

    /// Adds ` #tag` at the end of the text of the task, before a block ID and before trailing spaces.
    private static func insertTag(_ name: String, into source: String, blockID: String?) -> String {
        var scalars = Array(source.unicodeScalars)
        var end = scalars.count
        while end > 0, scalars[end - 1].properties.isWhitespace { end -= 1 }
        if let blockID {
            let suffix = Array(("^" + blockID).unicodeScalars)
            if end >= suffix.count, Array(scalars[(end - suffix.count)..<end]) == suffix {
                end -= suffix.count
                while end > 0, scalars[end - 1].properties.isWhitespace { end -= 1 }
                scalars.insert(contentsOf: Array((" #" + name).unicodeScalars), at: end)
                return String(String.UnicodeScalarView(scalars))
            }
        }
        scalars.insert(contentsOf: Array((" #" + name).unicodeScalars), at: end)
        return String(String.UnicodeScalarView(scalars))
    }
}
