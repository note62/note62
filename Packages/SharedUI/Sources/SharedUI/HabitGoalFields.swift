import SwiftUI
import TasksKit

extension HabitDraft.Frequency {
    /// The name of the choice in New Habit….
    public var title: LocalizedStringKey {
        switch self {
        case .daily: "Every day"
        case .weekdays: "Chosen days"
        case .weekly: "Every week"
        case .perWeek: "Days per week"
        case .perMonth: "Days per month"
        }
    }
}

extension HabitDraft {
    /// The short name of a day of the week in the language of `locale`.
    public static func name(of day: TaskWeekday, locale: Locale) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        // The symbols of the calendar start on Sunday, `TaskWeekday` on Monday.
        let names = calendar.shortStandaloneWeekdaySymbols
        let index = TaskWeekday.allCases.firstIndex(of: day) ?? 0
        return names[(index + 1) % names.count]
    }
}

#if os(iOS)
/// The choice of how often of New Habit… on the iPhone and the iPad; the Mac has its own controls (docs/09).
public struct HabitGoalFields: View {
    @Binding private var draft: HabitDraft
    @Environment(\.locale) private var locale

    public init(draft: Binding<HabitDraft>) {
        _draft = draft
    }

    public var body: some View {
        Picker("How often", selection: $draft.frequency) {
            ForEach(HabitDraft.Frequency.allCases, id: \.self) { frequency in
                Text(frequency.title).tag(frequency)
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

    /// The days as buttons that stay pressed, Monday first as the week of a habit.
    private var days: some View {
        HStack(spacing: 4) {
            ForEach(TaskWeekday.allCases, id: \.self) { day in
                Toggle(
                    isOn: Binding(
                        get: { draft.weekdays.contains(day) },
                        set: { on in
                            if on { draft.weekdays.insert(day) } else { draft.weekdays.remove(day) }
                        })
                ) {
                    Text(verbatim: HabitDraft.name(of: day, locale: locale))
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
#endif
