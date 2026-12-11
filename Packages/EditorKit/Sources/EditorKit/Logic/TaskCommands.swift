import Foundation
import MarkdownKit

extension EditorCommands {
    private static func character(of state: TaskMarkerState) -> String {
        switch state {
        case .open: " "
        case .inProgress: "@"
        case .done: "x"
        case .cancelled: "-"
        }
    }

    private static func state(of character: UInt16) -> TaskMarkerState? {
        switch character {
        case 0x20: .open
        case 0x40: .inProgress
        case 0x78, 0x58: .done
        case 0x2D: .cancelled
        default: nil
        }
    }

    /// The task state of the line with the caret, if it is a task (used by the click on the checkbox too).
    public static func taskState(in text: NSString, at location: Int) -> TaskMarkerState? {
        let line = text.substring(with: text.lineParts(at: location).content)
        guard let box = ListLine.parse(line)?.checkbox else { return nil }
        return state(of: Array(line.utf16)[box.lowerBound + 1])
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
        let target: TaskMarkerState = current == .open || current == .inProgress ? .done : .open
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
        let task = TaskLine(text: line, box: box, parts: parts)
        return setState(current == target ? .open : target, of: task, selection: selection, in: text, context: context)
    }

    private static func setState(
        _ target: TaskMarkerState, of task: TaskLine, selection: NSRange, in text: NSString, context: EditorContext
    ) -> TextEdit? {
        var units = Array(task.text.utf16)
        units[task.box.lowerBound + 1] = character(of: target).utf16.first ?? 0x20
        var updated = String(decoding: units, as: UTF16.self)
        // An old `done:` goes away; a completed task gets today's.
        while let found = updated.range(of: #" done:\d{4}-\d{2}-\d{2}(?=\s|$)"#, options: .regularExpression) {
            updated.removeSubrange(found)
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
}
