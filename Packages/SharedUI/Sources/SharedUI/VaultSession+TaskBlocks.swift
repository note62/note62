import EditorKit
import Foundation
import IndexKit
import PreviewKit
import TasksKit
import VaultKit
import ViewsKit

/// The words of the task views that the package cannot localize itself (the app passes localized ones).
public struct TaskTexts: Sendable {
    public var overdue = "Overdue"
    public var today = "Today"
    /// The heading of a day of the upcoming view.
    public var day: @Sendable (Date) -> String = { $0.formatted(.dateTime.weekday(.wide).day().month(.wide)) }

    /// The explanation of an error of a `tasks` block, without its position (the app passes a localized one).
    public var queryError: @Sendable (TaskQueryError.Kind) -> String = {
        TaskQueryError.explanation(of: $0)
    }

    public init() {}

    /// The error of a block as the preview shows it: the localized explanation behind its position.
    func message(for error: TaskQueryError) -> String {
        "\(error.line):\(error.column): \(queryError(error.kind))"
    }
}

extension VaultSession {
    /// What the ```` ```tasks ```` blocks of a note show (docs/07, "Blok `tasks` v poznámce"): every block is
    /// evaluated over the index by the same function as the views of the sidebar. The result is by the key of the
    /// block (`PreviewTaskView.key(forBlock:)`); a block with a wrong query gets the error and no tasks. Without
    /// an index the blocks stay as placeholders (they are not in the result).
    public func taskBlockViews(in text: String, now: Date = Date()) async -> [String: PreviewTaskView] {
        let blocks = TaskQueryBlock.find(in: text)
        guard !blocks.isEmpty, let index, let context = TaskViewContext(now: now, timeZone: .current) else {
            return [:]
        }
        let lines = Self.sourceLines(of: text)
        var views: [String: PreviewTaskView] = [:]
        for block in blocks {
            let key = PreviewTaskView.key(forBlock: Self.body(of: block, in: lines))
            switch block.query {
            case .failure(let error):
                views[key] = PreviewTaskView(error: taskTexts.message(for: error))
            case .success(let query):
                guard let groups = try? await index.tasks(query, context: context) else { continue }
                views[key] = PreviewTaskView(items: Self.previewItems(groups, context: context, texts: taskTexts))
            }
        }
        return views
    }

    /// The lines of a note, split on `\n`, `\r\n` and `\r` like `TasksKit` does (so the line numbers agree).
    static func sourceLines(of text: String) -> [String] {
        var lines: [String] = []
        var current = String.UnicodeScalarView()
        var previousWasReturn = false
        for scalar in text.unicodeScalars {
            if scalar == "\n" {
                if !previousWasReturn {
                    lines.append(String(current))
                    current = String.UnicodeScalarView()
                }
                previousWasReturn = false
            } else if scalar == "\r" {
                lines.append(String(current))
                current = String.UnicodeScalarView()
                previousWasReturn = true
            } else {
                current.append(scalar)
                previousWasReturn = false
            }
        }
        if !current.isEmpty { lines.append(String(current)) }
        return lines
    }

    /// The text between the fences of a block, which is what the preview keys the block by.
    static func body(of block: TaskQueryBlock, in lines: [String]) -> String {
        guard block.startLine + 1 < lines.count else { return "" }
        var body = Array(lines[(block.startLine + 1)...min(block.endLine, lines.count - 1)])
        // `endLine` is the closing fence, or for a block that is never closed its last line.
        if block.endLine > block.startLine, let last = body.last {
            let trimmed = last.trimmingCharacters(in: .whitespaces)
            if trimmed.count >= 3, trimmed.allSatisfy({ $0 == "`" }) || trimmed.allSatisfy({ $0 == "~" }) {
                body.removeLast()
            }
        }
        return body.joined(separator: "\n")
    }

    static func previewItems(
        _ groups: [IndexedTaskGroup], context: TaskViewContext, texts: TaskTexts
    ) -> [PreviewTaskItem] {
        groups.flatMap { group in
            let title: String
            switch group.kind {
            case .overdue: title = texts.overdue
            case .today: title = texts.today
            case .day(let date): title = Self.date(date).map(texts.day) ?? date.description
            case .all: title = ""
            }
            return group.tasks.map { previewItem($0, group: title, today: context.today) }
        }
    }

    private static func date(_ day: TaskDate) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: 12))
    }

    static func previewItem(_ indexed: IndexedTask, group: String, today: TaskDate) -> PreviewTaskItem {
        let task = indexed.task
        let state: String
        switch task.state {
        case .open: state = "open"
        case .inProgress: state = "progress"
        case .done: state = "done"
        case .cancelled: state = "cancelled"
        }
        var due: String?
        if let value = task.due { due = "\(value.date)" + (value.time.map { " \($0)" } ?? "") }
        var repeatText: String?
        switch task.recurrence {
        case .interval(let count, let unit)?:
            repeatText = "every " + (count == 1 ? "" : "\(count) ") + unit.rawValue + (count == 1 ? "" : "s")
        case .weekdays(let days)?:
            repeatText = "every " + days.map(\.rawValue).joined(separator: ",")
        case nil:
            break
        }
        let name = (indexed.notePath as NSString).lastPathComponent
        return PreviewTaskItem(
            state: state, text: task.text, path: indexed.notePath, line: indexed.line, source: task.source,
            note: name.hasSuffix(".md") ? String(name.dropLast(3)) : name, due: due,
            isOverdue: task.due.map { $0.date < today } ?? false, priority: task.priority?.rawValue ?? 0,
            repeatText: repeatText,
            subtasks: indexed.subtaskCount > 0 ? "\(indexed.completedSubtaskCount)/\(indexed.subtaskCount)" : nil,
            group: group)
    }

    /// Toggles a task of a note, like a click on its circle does (docs/07, "Stavy"): open or in progress becomes
    /// done (with `done:`, a recurring task also gets its next occurrence), done or cancelled becomes open. The
    /// change is made on the line the view saw (`source`); when the note changed meanwhile and the line cannot be
    /// found again unambiguously, nothing is written. The open note changes in its editor (one edit that can be
    /// undone, saved as usual; so does a note closed with a failed write), any other note is written through the vault. Returns whether anything changed.
    /// - Throws: ``ViewEditError``, or a `VaultError`.
    @discardableResult
    public func toggleTask(inNote path: String, line: Int, source: String, now: Date = Date()) throws -> Bool {
        guard let item = TaskItem.parse(line: source), let today = TaskDate(now, in: .current) else { return false }
        let target: TaskState = item.state == .open || item.state == .inProgress ? .done : .open
        let edit = ViewEdit.updateTask(
            notePath: path, line: line, expectedSource: source, change: .setState(target, today: today))
        // A note closed with a failed write keeps its editor and retries; it holds the newest text, so the change
        // goes through it too (a direct write would be overwritten by the retry).
        let key = VaultPath.normalized(path)
        let editors = ([openNote] + unsavedClosedNotes.map(Optional.some)).compactMap { $0 }
            .filter { VaultPath.normalized($0.path) == key }
        if let open = editors.first {
            let updated = try ViewEditor.apply(edit, to: open.editor.text)
            if updated == open.editor.text { return false }
            if open.editor.applyTextChange(to: updated) { return true }
        }
        return try ViewEditor(vault: vault).apply(edit)
    }
}
