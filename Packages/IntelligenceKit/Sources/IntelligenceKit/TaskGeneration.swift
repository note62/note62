import Foundation
import TasksKit

/// One task as guided generation fills it in (docs/17): typed fields instead of a line of text. Every field is
/// untrusted: ``GeneratedTasks`` checks them before anything is written.
public struct GeneratedTask: Sendable, Hashable {
    public var title: String
    /// `YYYY-MM-DD`, or `nil`/empty for no due date.
    public var due: String?
    /// `high`, `medium` or `low` (also `!!!`, `!!`, `!`), or `nil`/empty for none.
    public var priority: String?
    public var tags: [String]

    public init(title: String, due: String? = nil, priority: String? = nil, tags: [String] = []) {
        self.title = title
        self.due = due
        self.priority = priority
        self.tags = tags
    }
}

/// Turns what a model returns for "convert to tasks" into task lines that are safe to write. The model fills typed
/// fields (guided generation) or writes lines of text (the way back for a provider without that); in both cases the
/// lines are read again by the parser of `TasksKit`, and a line that is not a plain open task is dropped.
enum GeneratedTasks {
    static let maxTasks = 50
    static let maxTextLength = 300
    /// Tags kept on one task; more are cut off, the task stays.
    static let maxTags = 5

    /// The task lines (`- [ ] text !! @2026-12-31 #tag`) of the typed tasks, without those that are not usable.
    static func lines(from tasks: [GeneratedTask]) -> [String] {
        var result: [String] = []
        for task in tasks {
            let text = singleLine(task.title)
            guard !text.isEmpty else { continue }
            var line = "- [ ] " + text
            if let priority = priority(from: task.priority), !hasPriorityToken(text) { line += " " + priority.token }
            let due = task.due.flatMap { TaskDate($0.trimmingCharacters(in: .whitespaces)) }
            if let due, !text.contains("@") { line += " @" + due.description }
            for tag in uniqueTags(task.tags).prefix(maxTags) where !text.lowercased().contains("#" + tag.lowercased()) {
                line += " #" + tag
            }
            if let safe = safeLine(line), !result.contains(safe) { result.append(safe) }
            if result.count == maxTasks { break }
        }
        return result
    }

    /// The line when it is one open task with nothing a model must not set (it is parsed as the app parses notes),
    /// else `nil`. A done or cancelled task, a `done:` date, a block ID and a second due date are not accepted; a
    /// task is always written open, whatever the answer says.
    static func safeLine(_ line: String) -> String? {
        guard line.count <= maxTextLength + 400, let item = TaskItem.parse(line: line), item.state == .open,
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
            guard !text.isEmpty, let safe = safeLine("- [ ] " + text), !result.contains(safe) else { continue }
            result.append(safe)
            if result.count == maxTasks { break }
        }
        return result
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
        return String(line.prefix(maxTextLength)).trimmingCharacters(in: .whitespaces)
    }

    private static func priority(from text: String?) -> TaskPriority? {
        switch text?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "high", "!!!": .high
        case "medium", "!!": .medium
        case "low", "!": .low
        default: nil
        }
    }

    private static func hasPriorityToken(_ text: String) -> Bool {
        text.split(separator: " ").contains { !$0.isEmpty && $0.allSatisfy { $0 == "!" } }
    }

    private static func uniqueTags(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        return tags.compactMap { raw in
            var name = raw.trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("#") { name.removeFirst() }
            guard let tag = TagSuggestions.normalized(name), seen.insert(tag.lowercased()).inserted else { return nil }
            return tag
        }
    }
}
