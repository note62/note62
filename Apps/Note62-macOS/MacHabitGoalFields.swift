import SharedUI
import SwiftUI
import TasksKit
import ThemeKit

/// The choice of how often of New Habit… with the controls of the Mac (docs/09); the iPhone and the iPad have
/// `HabitGoalFields`.
struct MacHabitGoalFields: View {
    @Binding var draft: HabitDraft
    @Environment(\.locale) private var locale
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("How often").chromeFont(12).foregroundStyle(chrome.muted)
                AppPopup(
                    options: HabitDraft.Frequency.allCases.map { ($0, Text($0.title)) },
                    selection: $draft.frequency)
                switch draft.frequency {
                case .perWeek:
                    AppPopup(
                        options: (1...7).map { ($0, Text("\($0)× a week")) }, selection: $draft.timesPerWeek)
                case .perMonth:
                    AppPopup(
                        options: (1...31).map { ($0, Text("\($0)× a month")) }, selection: $draft.timesPerMonth)
                case .daily, .weekly, .weekdays:
                    EmptyView()
                }
            }
            if draft.frequency == .weekdays { days }
        }
    }

    /// The days as buttons of a filter that is on or off, Monday first as the week of a habit.
    private var days: some View {
        HStack(spacing: 4) {
            ForEach(TaskWeekday.allCases, id: \.self) { day in
                let isOn = draft.weekdays.contains(day)
                Button {
                    if isOn { draft.weekdays.remove(day) } else { draft.weekdays.insert(day) }
                } label: {
                    Text(verbatim: HabitDraft.name(of: day, locale: locale))
                }
                .buttonStyle(AppButtonStyle(isOn ? .selected : .secondary, palette: chrome))
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }
}
