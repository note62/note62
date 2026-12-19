import Foundation
import TasksKit

/// Turns what a model returns for "convert to tasks" into task lines that are safe to write. The lines are read again
/// by the parser of `TasksKit`, and a line that is not a plain open task is dropped.
enum GeneratedTasks {
    static let maxTasks = 50
    static let maxTextLength = 300
    /// The longest line that is read at all; the text of a task is cut to `maxTextLength` after the parser has told
    /// it from the due date, the priority and the tags, which stay.
    static let maxLineLength = 2_000

    /// The line when it is one open task with nothing a model must not set (it is parsed as the app parses notes),
    /// else `nil`. A done or cancelled task, a `done:` date, a block ID and a second due date are not accepted; a
    /// task is always written open, whatever the answer says.
    static func safeLine(_ line: String) -> String? {
        guard line.count <= maxLineLength, let item = TaskItem.parse(line: line), item.state == .open,
            item.completedOn == nil, item.blockID == nil, !item.hasExtraDueDates, item.prefix.isEmpty,
            !item.text.trimmingCharacters(in: .whitespaces).isEmpty
        else { return nil }
        return item.source
    }

    /// The lines of a text answer: every non-empty line is a task, whatever its bullet, and is checked like the
    /// typed ones. `items` are the texts after the bullets were taken off.
    static func lines(fromItems items: [String]) -> [String] {
        var result: [String] = []
        for item in items {
            let text = singleLine(item)
            guard !text.isEmpty, let safe = safeLine("- [ ] " + text), let line = limited(safe),
                !result.contains(line)
            else { continue }
            result.append(line)
            if result.count == maxTasks { break }
        }
        return result
    }

    /// The line with its text cut to `maxTextLength` when it is longer; the due date, the priority, the recurrence
    /// and the tags are written again after the cut text, so no token is cut in half or lost.
    private static func limited(_ line: String) -> String? {
        guard let item = TaskItem.parse(line: line) else { return nil }
        guard item.text.count > maxTextLength else { return line }
        var cut = "- [ ] " + String(item.text.prefix(maxTextLength)).trimmingCharacters(in: .whitespaces)
        if let priority = item.priority { cut += " " + priority.token }
        if let due = item.due { cut += " " + due.description }
        if let recurrence = item.recurrence { cut += " " + recurrence.token }
        for tag in item.tags { cut += " #" + tag }
        return safeLine(cut)
    }

    // MARK: Fields

    private static func singleLine(_ text: String) -> String {
        var line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        line = line.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        // A checkbox or a bullet the model wrote itself is not part of the task.
        for marker in ["- [ ] ", "- [x] ", "- [X] ", "* [ ] ", "- ", "* ", "• "] where line.hasPrefix(marker) {
            line.removeFirst(marker.count)
            break
        }
        return String(line.prefix(maxLineLength)).trimmingCharacters(in: .whitespaces)
    }
}
