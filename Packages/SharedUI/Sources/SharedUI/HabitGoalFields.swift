import SwiftUI
import TasksKit

/// The choice of how often of New Habit…, the same on the Mac, the iPad and the iPhone.
public struct HabitGoalFields: View {
    @Binding private var draft: HabitDraft
    @Environment(\.locale) private var locale

    public init(draft: Binding<HabitDraft>) {
        _draft = draft
    }

    public var body: some View {
        Picker("How often", selection: $draft.frequency) {
            ForEach(HabitDraft.Frequency.allCases, id: \.self) { frequency in
                Text(title(frequency)).tag(frequency)
            }
        }
        switch draft.frequency {
        case .daily, .weekly:
            EmptyView()
        case .weekdays:
            days
        case .perWeek:
            Stepper("\(draft.timesPerWeek)× a week", value: $draft.timesPerWeek, in: 1...7)
        case .perMonth:
            Stepper("\(draft.timesPerMonth)× a month", value: $draft.timesPerMonth, in: 1...31)
        }
    }

    private func title(_ frequency: HabitDraft.Frequency) -> LocalizedStringKey {
        switch frequency {
        case .daily: "Every day"
        case .weekdays: "Chosen days"
        case .weekly: "Every week"
        case .perWeek: "Days per week"
        case .perMonth: "Days per month"
        }
    }

    /// The days as buttons that stay pressed, Monday first as the week of a habit.
    private var days: some View {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        // The symbols of the calendar start on Sunday.
        let names = calendar.shortStandaloneWeekdaySymbols
        return HStack(spacing: 4) {
            ForEach(Array(TaskWeekday.allCases.enumerated()), id: \.element) { index, day in
                Toggle(
                    isOn: Binding(
                        get: { draft.weekdays.contains(day) },
                        set: { on in
                            if on { draft.weekdays.insert(day) } else { draft.weekdays.remove(day) }
                        })
                ) {
                    Text(verbatim: names[(index + 1) % names.count])
                        .font(.footnote)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(maxWidth: .infinity)
                }
                .toggleStyle(.button)
            }
        }
    }
}
