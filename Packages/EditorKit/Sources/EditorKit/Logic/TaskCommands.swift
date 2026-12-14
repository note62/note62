import Foundation
import MarkdownKit
import TasksKit

extension EditorCommands {
    private static func character(of state: TaskMarkerState) -> String {
        switch state {
        case .open: " "
        case .inProgress: "@"
        case .done: "x"
        case .cancelled: "-"
        case .postponed: "~"
        }
    }

    private static func state(of character: UInt16) -> TaskMarkerState? {
        switch character {
        case 0x20: .open
        case 0x40: .inProgress
        case 0x78, 0x58: .done
        case 0x2D: .cancelled
        case 0x7E: .postponed
        default: nil
        }
    }

    /// The task state of the line with the caret, if it is a task (used by the click on the checkbox too).
    public static func taskState(in text: NSString, at location: Int) -> TaskMarkerState? {
        let line = text.substring(with: text.lineParts(at: location).content)
        guard let box = ListLine.parse(line)?.checkbox else { return nil }
        return state(of: Array(line.utf16)[box.lowerBound + 1])
    }

    /// The offset of the `[` of the checkbox in the line at `location`, or `nil` when it is not a task.
    static func checkboxStart(in text: NSString, at location: Int) -> Int? {
        let parts = text.lineParts(at: location)
        guard let box = ListLine.parse(text.substring(with: parts.content))?.checkbox else { return nil }
        return parts.content.location + box.lowerBound
    }

    /// The range of the `done:YYYY-MM-DD` token of a task line with the space before it, or `nil`. Like in
    /// `TasksKit`, the first one counts and a `done:` in inline code, a link, a URL or a comment is plain text.
    static func doneToken(in line: String) -> NSRange? {
        let units = Array(line.utf16)
        let protected = MarkdownTokenizer(line).tokens.filter {
            switch $0.kind {
            case .inlineCode, .link, .image, .wikilink, .embed, .url, .comment, .math, .linkReference, .imageReference,
                .footnoteReference, .mathBlock, .linkDefinition, .linkTarget:
                true
            default: false
            }
        }
        let key = Array("done:".utf16)
        var index = 0
        while index + 15 <= units.count {
            defer { index += 1 }
            guard units[index..<(index + 5)].elementsEqual(key),
                index == 0 || units[index - 1] == 0x20 || units[index - 1] == 0x09
            else { continue }
            guard isTaskDate(units, at: index + 5) else { continue }
            let end = index + 15
            let boundary = end >= units.count || [0x20, 0x09, 0x2C, 0x3B, 0x2E, 0x29].contains(units[end])
            guard boundary, !protected.contains(where: { $0.range.contains(index) }) else { continue }
            // The space before the token goes with it.
            let start = index > 0 ? index - 1 : index
            return NSRange(location: start, length: end - start)
        }
        return nil
    }

    /// Whether `units[at...]` starts with a valid `YYYY-MM-DD`.
    private static func isTaskDate(_ units: [UInt16], at start: Int) -> Bool {
        guard start + 10 <= units.count else { return false }
        func number(_ range: Range<Int>) -> Int? { Int(String(decoding: units[range], as: UTF16.self)) }
        guard units[start + 4] == 0x2D, units[start + 7] == 0x2D, let month = number((start + 5)..<(start + 7)),
            let day = number((start + 8)..<(start + 10)), number(start..<(start + 4)) != nil,
            (1...12).contains(month), (1...31).contains(day)
        else { return false }
        return true
    }

    /// The line of a task and where its checkbox is.
    private struct TaskLine {
        var text: String
        var box: Range<Int>
        var parts: (full: NSRange, content: NSRange)
    }

    static func toggleTask(in text: NSString, selection: NSRange, context: EditorContext) -> TextEdit? {
        guard context.lineKind == .plain else { return nil }
        let parts = text.lineParts(at: selection.location)
        let line = text.substring(with: parts.content)
        guard let item = ListLine.parse(line) else { return nil }
        guard let box = item.checkbox else {
            // A plain list item becomes an open task.
            let replacement = Replacement(
                range: NSRange(location: parts.content.location + item.contentStart, length: 0), text: "[ ] ")
            return combined([replacement], in: text, selection: selection)
        }
        guard let current = state(of: Array(line.utf16)[box.lowerBound + 1]) else { return nil }
        if current == .open || current == .inProgress {
            let start = parts.content.location
            let recurring = completeRecurring(
                in: text, lineStart: start, line: line, selection: selection, today: context.today)
            if let recurring { return recurring }
        }
        let target: TaskMarkerState = current == .open || current == .inProgress ? .done : .open
        if current == .done {
            let reopened = reopenRecurring(.open, in: text, lineStart: parts.content.location, selection, context)
            if let reopened { return reopened }
        }
        let task = TaskLine(text: line, box: box, parts: parts)
        return setState(target, of: task, selection: selection, in: text, context: context)
    }

    static func setTask(
        _ target: TaskMarkerState, in text: NSString, selection: NSRange, context: EditorContext
    ) -> TextEdit? {
        guard context.lineKind == .plain else { return nil }
        let parts = text.lineParts(at: selection.location)
        let line = text.substring(with: parts.content)
        guard let box = ListLine.parse(line)?.checkbox,
            let current = state(of: Array(line.utf16)[box.lowerBound + 1])
        else { return nil }
        let result: TaskMarkerState = current == target ? .open : target
        // A postponed repeating task that is completed gets its next occurrence, like an open one (docs/07).
        if current == .postponed, result == .done {
            let recurring = completeRecurring(
                in: text, lineStart: parts.content.location, line: line, selection: selection, today: context.today)
            if let recurring { return recurring }
        }
        if current == .done, result == .open || result == .inProgress {
            let state: TaskState = result == .open ? .open : .inProgress
            let reopened = reopenRecurring(state, in: text, lineStart: parts.content.location, selection, context)
            if let reopened { return reopened }
        }
        let task = TaskLine(text: line, box: box, parts: parts)
        return setState(result, of: task, selection: selection, in: text, context: context)
    }

    private static func setState(
        _ target: TaskMarkerState, of task: TaskLine, selection: NSRange, in text: NSString, context: EditorContext
    ) -> TextEdit? {
        var units = Array(task.text.utf16)
        units[task.box.lowerBound + 1] = character(of: target).utf16.first ?? 0x20
        var updated = String(decoding: units, as: UTF16.self)
        // The old `done:` goes away (the first one that is a token, see `doneToken`); a completed task gets today's.
        if let old = doneToken(in: updated) {
            updated = (updated as NSString).replacingCharacters(in: old, with: "")
        }
        if target == .done {
            let token = " done:" + context.today
            if let id = updated.range(of: #"\s\^[\w-]+\s*$"#, options: .regularExpression) {
                updated.insert(contentsOf: token, at: id.lowerBound)
            } else {
                while updated.last == " " || updated.last == "\t" { updated.removeLast() }
                updated += token
            }
        }
        // Only what differs from the first changed character on is replaced.
        let from = task.box.lowerBound + 1
        let replacement = Replacement(
            range: NSRange(location: task.parts.content.location + from, length: task.parts.content.length - from),
            text: (updated as NSString).substring(from: from))
        return combined([replacement], in: text, selection: selection)
    }

    /// Completes a recurring task (docs/07, "Opakování"): the line becomes done and a new open occurrence with the
    /// next date is inserted above it. `TasksKit` does it on the whole text; the result is turned into one edit
    /// (the part between the common start and end of the two texts), so the undo stack and the caret stay sane.
    /// `nil` when the line is not an open recurring task (the plain toggle then applies).
    private static func completeRecurring(
        in text: NSString, lineStart: Int, line: String, selection: NSRange, today: String
    ) -> TextEdit? {
        guard let day = TaskDate(today), let number = lineNumber(in: text, atOffset: lineStart),
            let completion = TaskItem.completeRecurring(in: text as String, line: number, today: day),
            // the line `TasksKit` found is the one of the editor (the two split lines the same way)
            TaskItem.parseAll(in: text as String).first(where: { $0.lineNumber == number })?.source == line
        else { return nil }
        let caret = min(selection.location, (completion.text as NSString).length)
        return TextEdit.replacing(text as String, with: completion.text, selection: NSRange(location: caret, length: 0))
    }

    /// Reopens a done recurring task (docs/07, "Opakování"): `TasksKit` also removes the occurrence that the
    /// completion inserted above it. `nil` when the line is not a done recurring task with such an occurrence (the
    /// plain change of the marker then applies).
    private static func reopenRecurring(
        _ state: TaskState, in text: NSString, lineStart: Int, _ selection: NSRange, _ context: EditorContext
    ) -> TextEdit? {
        let line = text.substring(with: text.lineParts(at: lineStart).content)
        guard let day = TaskDate(context.today), let number = lineNumber(in: text, atOffset: lineStart),
            let result = TaskItem.reopenRecurring(in: text as String, line: number, to: state, today: day),
            TaskItem.parseAll(in: text as String).first(where: { $0.lineNumber == number })?.source == line
        else { return nil }
        // The caret stays on the task: the line moved up by the removed one, and only the part of the line that
        // changed (the `done:` token) moves what is after it.
        let above = text.lineParts(at: lineStart - 1).full.length
        var oldUnits = Array(line.utf16)
        let newUnits = Array(
            (result as NSString).substring(with: (result as NSString).lineParts(at: lineStart - above).content).utf16)
        // the marker is one unit that is replaced by another: it does not move anything after it
        if let box = ListLine.parse(line)?.checkbox, box.lowerBound + 1 < min(oldUnits.count, newUnits.count) {
            oldUnits[box.lowerBound + 1] = newUnits[box.lowerBound + 1]
        }
        var prefix = 0
        while prefix < min(oldUnits.count, newUnits.count), oldUnits[prefix] == newUnits[prefix] { prefix += 1 }
        var suffix = 0
        let room = min(oldUnits.count, newUnits.count) - prefix
        while suffix < room, oldUnits[oldUnits.count - 1 - suffix] == newUnits[newUnits.count - 1 - suffix] {
            suffix += 1
        }
        let offset = min(max(0, selection.location - lineStart), oldUnits.count)
        let inLine =
            offset <= prefix
            ? offset : offset >= oldUnits.count - suffix ? offset - (oldUnits.count - newUnits.count) : prefix
        let caret = min(lineStart - above + inLine, (result as NSString).length)
        return TextEdit.replacing(text as String, with: result, selection: NSRange(location: caret, length: 0))
    }

    /// The 0-based number of the line that starts at `offset`, counting `\n`, `\r\n` and `\r` like `TasksKit`.
    private static func lineNumber(in text: NSString, atOffset offset: Int) -> Int? {
        var number = 0
        var index = 0
        while index < offset {
            let unit = text.character(at: index)
            if unit == 0x0D, index + 1 < text.length, text.character(at: index + 1) == 0x0A { index += 1 }
            if unit == 0x0A || unit == 0x0D { number += 1 }
            index += 1
        }
        return index == offset ? number : nil
    }
}
