import SwiftUI
import TasksKit

/// The popover that changes the due date of a task in a view (docs/07, "Výběr data a času", design: quick choices
/// Today, Tomorrow, Next Week, No Time, then the calendar and the time). A quick choice applies at once, the calendar
/// with the time applies with "Set".
struct DuePopover: View {
    let due: TaskDue?
    let apply: (TaskDue?) -> Void
    @Environment(\.chrome) private var chrome
    @State private var date: Date
    @State private var hasTime: Bool
    @State private var time: Date

    init(due: TaskDue?, apply: @escaping (TaskDue?) -> Void) {
        self.due = due
        self.apply = apply
        let day = due?.date ?? TaskDates.day(Date())
        _date = State(initialValue: day.flatMap(TaskDates.date) ?? Date())
        _hasTime = State(initialValue: due?.time != nil)
        let time = due?.time
        _time = State(
            initialValue: TaskDates.calendar.date(
                bySettingHour: time?.hour ?? 9, minute: time?.minute ?? 0, second: 0, of: Date()) ?? Date())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                chip("Today") { quick(days: 0) }
                chip("Tomorrow") { quick(days: 1) }
                chip("Next Week") { quick(days: 7) }
                if due?.time != nil { chip("No Time") { apply(due.map { TaskDue(date: $0.date) }) } }
            }
            DatePicker("Date", selection: $date, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
            Divider()
            HStack(spacing: 8) {
                Toggle("Time", isOn: $hasTime)
                if hasTime {
                    DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute).labelsHidden()
                }
                Spacer(minLength: 0)
            }
            HStack {
                if due != nil { Button("Remove Date", role: .destructive) { apply(nil) } }
                Spacer(minLength: 0)
                Button("Set") { apply(chosen) }.keyboardShortcut(.defaultAction)
            }
        }
        .chromeFont(12.5)
        .padding(14)
        .frame(width: 292)
    }

    private var chosen: TaskDue? {
        guard let day = TaskDates.day(date) else { return nil }
        guard hasTime else { return TaskDue(date: day) }
        let parts = TaskDates.calendar.dateComponents([.hour, .minute], from: time)
        return TaskDue(date: day, time: TaskTime(hour: parts.hour ?? 0, minute: parts.minute ?? 0))
    }

    /// A quick choice keeps the time of the task.
    private func quick(days: Int) {
        guard let today = TaskDates.day(Date()), let day = today.adding(days: days) else { return }
        apply(TaskDue(date: day, time: due?.time))
    }

    private func chip(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .chromeFont(12, .medium)
                .foregroundStyle(chrome.text)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .overlay(Capsule().strokeBorder(chrome.border))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
