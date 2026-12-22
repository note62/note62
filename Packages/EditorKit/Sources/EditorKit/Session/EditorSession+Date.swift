import Foundation
import TasksKit

// MARK: Date and time

extension EditorSession {
    /// The date popover for the caret: a `@` typed (with `typingOnly`, what is shown after an edit) or a date
    /// the caret is in (a click on it).
    public func dateContext(at caret: Int, typingOnly: Bool = false) -> DatePickContext? {
        guard let buffer else { return nil }
        let text = buffer.text as NSString
        return typingOnly
            ? DatePicking.typingContext(in: text, caret: caret) : DatePicking.context(in: text, caret: caret)
    }

    /// Puts the chosen date, time and recurrence into the text as one edit (one step of undo); the caret goes
    /// behind the date (behind the recurrence for a click on it). `today` decides whether a task without a due
    /// date gets one (`DatePicking.edit`).
    public func applyDate(_ value: DatePickerValue, in context: DatePickContext, today: TaskDate? = nil) {
        guard let buffer,
            let edit = DatePicking.edit(applying: value, in: context, text: buffer.text as NSString, today: today)
        else { return }
        buffer.applyCommand(edit)
    }

    /// Puts the value of the date sheet of iOS into the text as one edit; nothing when the line changed while the
    /// sheet was open (`DateSheetRequest.edit`). Returns the edit that was applied, whose `selection` (behind
    /// the date, or the recurrence) is where the caret goes.
    @discardableResult
    public func applyDate(_ value: DatePickerValue, for request: DateSheetRequest, today: TaskDate) -> TextEdit? {
        guard let buffer, let edit = request.edit(applying: value, in: buffer.text as NSString, today: today) else {
            return nil
        }
        buffer.applyCommand(edit)
        return edit
    }
}
