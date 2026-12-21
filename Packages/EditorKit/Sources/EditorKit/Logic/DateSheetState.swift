import Foundation
import TasksKit

/// The state of the date sheet of iOS (docs/07, "Výběr data a času"): the day, the time, and for a task the Repeat
/// row with the custom recurrence editor. The same quick choices (`RecurrenceQuickChoice`) and the same editor model
/// (`RecurrenceDraft`) as the date picker of the Mac; the sheet only draws it natively.
public struct DateSheetState: Equatable, Sendable {
    public var date: TaskDate
    public var time: TaskTime?
    /// Whether the line is a task, so the Repeat row is shown.
    public let allowsRecurrence: Bool
    /// The recurrence the value has now (the last valid one while the editor holds an invalid number).
    public private(set) var recurrence: TaskRecurrence?
    /// The custom editor, open after "Custom…" or for a recurrence that is no quick choice.
    public private(set) var draft: RecurrenceDraft?

    /// `openEditor` opens it with the custom editor ("Custom…" of the Repeat menu of a task row).
    public init(value: DatePickerValue, allowsRecurrence: Bool, openEditor: Bool = false) {
        date = value.date
        time = value.time
        self.allowsRecurrence = allowsRecurrence
        recurrence = allowsRecurrence ? value.recurrence : nil
        if allowsRecurrence, openEditor || RecurrenceQuickChoice.choice(for: recurrence) == .custom {
            choose(.custom)
        }
    }

    /// The quick choice the Repeat row shows.
    public var choice: RecurrenceQuickChoice {
        draft != nil ? .custom : RecurrenceQuickChoice.choice(for: recurrence)
    }

    /// "Custom…" opens the editor with the current recurrence (or every week); the others set their recurrence and
    /// close it.
    public mutating func choose(_ choice: RecurrenceQuickChoice) {
        guard allowsRecurrence else { return }
        if choice == .custom {
            guard draft == nil else { return }
            let opened = RecurrenceDraft(recurrence, start: date)
            draft = opened
            recurrence = opened.recurrence
        } else {
            draft = nil
            recurrence = choice.recurrence
        }
    }

    /// Changes the editor; a valid result becomes the recurrence of the value.
    public mutating func editDraft(_ change: (inout RecurrenceDraft) -> Void) {
        guard var current = draft else { return }
        change(&current)
        draft = current
        if let valid = current.recurrence { recurrence = valid }
    }

    /// The editor holds a recurrence that can be written (numbers in range).
    public var isValid: Bool { draft.map { $0.recurrence != nil } ?? true }

    /// What "Set" writes; nil while the editor is not valid.
    public var value: DatePickerValue? {
        guard isValid else { return nil }
        return DatePickerValue(date: date, time: time, recurrence: recurrence)
    }

    /// The localized summary of the recurrence and its next three dates after the chosen day, while the editor is
    /// open.
    public var summary: (text: String, next: [TaskDate])? {
        guard draft != nil, let recurrence else { return nil }
        return (RecurrenceLabel.text(for: recurrence), recurrence.preview(after: date))
    }
}
