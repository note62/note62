import Foundation
import MarkdownKit

/// The task button of the bar above the iOS keyboard (docs/03). A marker put after arbitrary indentation can be
/// no task: four or more columns of indent make code of the line (a top-level blank line with four spaces), and
/// a line that was the underline of a heading (`===`) would take the heading of the line above with it. So
/// the indent is normalized when the marker is put in, and the result is used only when `MarkdownKit` reads a
/// checkbox on every changed line and every other line of the note as before; otherwise there is no edit.
extension EditorCommands {
    /// How the indent between the quote markers and the marker of a new task is treated.
    private enum IndentPolicy: CaseIterable {
        /// As it is (inside a list item the continuation indent makes a nested task).
        case keep
        /// At most three columns.
        case clipped
        case none
    }

    /// Every line of the selection that is not a task becomes one: a list item gets the checkbox, another line
    /// gets `- [ ] ` after its quote markers and indent. Lines that already are tasks stay. `nil` when there is
    /// nothing to change, or when no way to put the marker in keeps the note as it was.
    static func insertTask(in text: NSString, selection: NSRange, context: EditorContext) -> TextEdit? {
        guard context.lineKind == .plain else { return nil }
        var before: CodeLines?
        // The absolute index of the first line walks the whole note: only the check of an edit needs it.
        var firstLine: Int?
        var tried: Set<String> = []
        for policy in IndentPolicy.allCases {
            guard let plan = taskPlan(in: text, selection: selection, policy: policy),
                let edit = combined(plan.replacements, in: text, selection: selection),
                tried.insert(edit.replacement).inserted
            else { continue }
            let old = before ?? CodeLines(text)
            before = old
            let new = text.replacingCharacters(in: edit.range, with: edit.replacement) as NSString
            let first = firstLine ?? CodeLines.lineIndex(of: plan.firstOffset, in: text)
            firstLine = first
            if isTaskEditClean(CodeLines(new), old: old, changed: plan.lines.map { first + $0 }) { return edit }
        }
        return nil
    }

    /// Whether the task button has anything to do at the selection (no check of the note: for greying out). It
    /// reads the selected lines only, whatever the length of the note.
    static func canInsertTask(in text: NSString, selection: NSRange) -> Bool {
        guard let plan = taskPlan(in: text, selection: selection, policy: .keep) else { return false }
        return !plan.replacements.isEmpty
    }

    private struct TaskPlan {
        var replacements: [Replacement]
        /// The lines that got a marker, counted from the first line of the selection (in the old and the new text
        /// alike).
        var lines: [Int]
        /// Where the first line of the selection starts.
        var firstOffset: Int
    }

    private static func taskPlan(in text: NSString, selection: NSRange, policy: IndentPolicy) -> TaskPlan? {
        var replacements: [Replacement] = []
        var lines: [Int] = []
        let ranges = lineRanges(in: text, selection: selection)
        for (offset, parts) in ranges.enumerated() {
            let line = text.substring(with: parts.content)
            let start = parts.content.location
            // Blank lines of a selection stay blank; the caret on a blank line makes a task of it.
            if selection.length > 0, isBlankOrQuoteOnly(line) { continue }
            if let item = ListLine.parse(line) {
                guard item.checkbox == nil else { continue }
                replacements.append(
                    Replacement(range: NSRange(location: start + item.contentStart, length: 0), text: "[ ] "))
            } else {
                replacements.append(plainLineMarker(line, start: start, policy: policy))
            }
            lines.append(offset)
        }
        return replacements.isEmpty
            ? nil
            : TaskPlan(replacements: replacements, lines: lines, firstOffset: ranges.first?.content.location ?? 0)
    }

    /// The marker of a line that is no list item, in place of its indent after the quote markers.
    private static func plainLineMarker(_ line: String, start: Int, policy: IndentPolicy) -> Replacement {
        let units = Array(line.utf16)
        var end = 0
        var afterQuote = 0
        while end < units.count, [0x20, 0x09, 0x3E].contains(units[end]) {
            if units[end] == 0x3E {
                afterQuote = end + 1
                // The space after `>` belongs to the marker of the quote.
                if afterQuote < units.count, units[afterQuote] == 0x20 { afterQuote += 1 }
            }
            end += 1
        }
        let region = NSRange(location: start + min(afterQuote, end), length: end - min(afterQuote, end))
        let columns = units[min(afterQuote, end)..<end].reduce(0) { $0 + ($1 == 0x09 ? 4 : 1) }
        switch policy {
        case .keep:
            return Replacement(range: NSRange(location: start + end, length: 0), text: "- [ ] ")
        case .clipped:
            return Replacement(range: region, text: String(repeating: " ", count: min(columns, 3)) + "- [ ] ")
        case .none:
            return Replacement(range: region, text: "- [ ] ")
        }
    }

    /// A checkbox on every changed line, and every other line (the number of lines is the same) is covered by the
    /// same block-level constructs as before.
    private static func isTaskEditClean(_ new: CodeLines, old: CodeLines, changed: [Int]) -> Bool {
        guard new.blocks.count == old.blocks.count, changed.allSatisfy({ new.checkboxLines.contains($0) }) else {
            return false
        }
        let touched = Set(changed)
        for index in 0..<new.blocks.count where !touched.contains(index) && !same(old, index, new, index) {
            return false
        }
        return true
    }

    /// Nothing but whitespace and quote markers.
    private static func isBlankOrQuoteOnly(_ line: String) -> Bool {
        line.utf16.allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x3E }
    }
}
