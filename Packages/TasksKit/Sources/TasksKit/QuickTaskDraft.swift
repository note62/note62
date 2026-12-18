import Foundation

/// The text of a task typed in the quick entry window (docs/07, "Rychlé zadání"): one line whose tokens (`@date`,
/// `!!`, `every week`, `#tag`) are read by the grammar of ``TaskItem`` (no parser of its own), so the chips under the
/// field show what the line already says. Setting a chip writes the token into the line, again through
/// ``TaskItem``, so the rest of the text stays as typed.
public struct QuickTaskDraft: Sendable, Equatable {
    /// The line as typed: line breaks are spaces, no bullet.
    public private(set) var text: String

    /// The task line the text is parsed as.
    private static let bullet = "- [ ] "

    public init(text: String) {
        self.text = Self.oneLine(text)
    }

    private static func oneLine(_ text: String) -> String {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).joined(separator: " ")
    }

    private var item: TaskItem? { TaskItem.parse(line: Self.bullet + text) }

    public var due: TaskDue? { item?.due }
    public var priority: TaskPriority? { item?.priority }
    public var recurrence: TaskRecurrence? { item?.recurrence }
    /// Tags without `#`, in order of appearance.
    public var tags: [String] { item?.tags ?? [] }
    /// The text without the tokens; empty when nothing but tokens was typed (such a line is not added).
    public var title: String { item?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }

    public mutating func setDue(_ due: TaskDue?) { edit { $0.setDue(due) } }
    public mutating func setPriority(_ priority: TaskPriority?) { edit { $0.setPriority(priority) } }
    public mutating func setRecurrence(_ recurrence: TaskRecurrence?) { edit { $0.setRecurrence(recurrence) } }

    /// Adds `#name` at the end of the text (before a block ID) unless the line has the tag already (any case). A
    /// name that is not a tag for the grammar (empty, with spaces) changes nothing.
    public mutating func addTag(_ name: String) { edit { $0.addTag(name) } }

    /// Removes the tag `#name` (any case) as the grammar reads it; the same words in inline code stay.
    public mutating func removeTag(_ name: String) { edit { $0.removeTag(name) } }

    /// The line to write as a task, or `nil` when it has no text of its own.
    public var line: String? {
        guard !title.isEmpty else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func trimmedEnd(_ text: String) -> String {
        var result = text
        while result.last?.isWhitespace == true { result.removeLast() }
        return result
    }

    private mutating func edit(_ change: (inout TaskItem) -> Void) {
        guard var item else { return }
        change(&item)
        text = Self.trimmedEnd(String(item.source.dropFirst(Self.bullet.count)))
    }
}

/// What a key does in the quick entry window.
public enum QuickTaskKey: Sendable, Equatable {
    /// Return: adds the task and closes the window.
    case addAndClose
    /// ⌘Return: adds the task and keeps the window open with an empty field.
    case addAndKeepOpen

    /// What happens to the window after a successful add.
    public var closesWindow: Bool { self == .addAndClose }
}
