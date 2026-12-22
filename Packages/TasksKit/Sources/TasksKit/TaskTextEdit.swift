import Foundation

extension TaskItem {
    /// Edits the task on `line` (0-based) of `text` and returns the whole new text; every other character is
    /// unchanged. Returns nil when `line` is out of range or is not a task (including tasks in code blocks).
    ///
    /// ```swift
    /// let new = TaskItem.edit(in: note, line: 3) { $0.setState(.done, completedOn: today) }
    /// ```
    public static func edit(in text: String, line: Int, _ body: (inout TaskItem) -> Void) -> String? {
        guard line >= 0 else { return nil }
        let lines = splitLines(text)
        guard line < lines.count, var task = parseAll(in: text).first(where: { $0.lineNumber == line }) else {
            return nil
        }
        body(&task)
        var result = String.UnicodeScalarView()
        for (number, original) in lines.enumerated() {
            if number == line {
                result.append(contentsOf: task.rendered.unicodeScalars)
            } else {
                result.append(contentsOf: original.content)
                result.append(contentsOf: original.ending.unicodeScalars)
            }
        }
        return String(result)
    }
}
