#if os(iOS)
import SwiftUI
import TasksKit
import ThemeKit

/// The colors of the theme for the date sheet: the app and the editor each pass their own.
public struct DateSheetColors: Sendable {
    let background: Color
    let bar: Color
    let accent: Color
    let scheme: ColorScheme
    let states: StateColors

    public init(background: Color, bar: Color, accent: Color, scheme: ColorScheme, states: StateColors) {
        self.background = background
        self.bar = bar
        self.accent = accent
        self.scheme = scheme
        self.states = states
    }
}

/// The date picker of iOS (docs/07, "Výběr data a času"): a native sheet with the calendar, the time, and for a task
/// the Repeat row with the custom recurrence editor. The state and its rules are in `DateSheetState`, shared with
/// the tests; the sheet only draws them with the controls of the system.
public struct DateSheet: View {
    @State private var state: DateSheetState
    @State private var intervalText: String
    @State private var countText: String
    private let colors: DateSheetColors
    private let set: (DatePickerValue) -> Void
    private let remove: (() -> Void)?
    private let close: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    /// `remove` adds "Remove date" (a task that has one). `set` and `remove` are called before the sheet closes.
    /// `close` closes it when UIKit presented it (the editor); else it dismisses itself.
    public init(
        value: DatePickerValue, allowsRecurrence: Bool, openEditor: Bool = false, colors: DateSheetColors,
        set: @escaping (DatePickerValue) -> Void, remove: (() -> Void)? = nil,
        close: (() -> Void)? = nil
    ) {
        let initial = DateSheetState(value: value, allowsRecurrence: allowsRecurrence, openEditor: openEditor)
        _state = State(initialValue: initial)
        _intervalText = State(initialValue: String(initial.draft?.interval ?? 1))
        _countText = State(initialValue: String(initial.draft?.endCount ?? 10))
        self.colors = colors
        self.set = set
        self.remove = remove
        self.close = close
    }

    private func finish() {
        if let close { close() } else { dismiss() }
    }

    private func string(_ key: String) -> String { Bundle.module.localizedString(forKey: key, value: nil, table: nil) }

    /// A word beside a number field in the form for the number.
    private func word(_ key: String, _ count: Int) -> String { RecurrenceLabel.word(key, for: count) }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker(
                        selection: Binding(
                            get: { Self.instant(state.date) },
                            set: { picked in if let day = TaskDate(picked, in: .current) { state.date = day } }),
                        displayedComponents: .date
                    ) { Text(verbatim: string("date.accessibility.label")) }
                    .datePickerStyle(.graphical)
                    timeRows
                }
                if state.allowsRecurrence {
                    Section {
                        Picker(
                            selection: Binding(get: { state.choice }, set: { choice in choose(choice) })
                        ) {
                            ForEach(RecurrenceQuickChoice.allCases, id: \.self) { choice in
                                Text(verbatim: choice.title).tag(choice)
                            }
                        } label: {
                            Text(verbatim: string("date.repeat"))
                        }
                    } footer: {
                        summary
                    }
                    if let draft = state.draft { editor(draft) }
                }
                if let remove {
                    Section {
                        Button(role: .destructive) {
                            remove()
                            finish()
                        } label: {
                            Text(verbatim: string("date.remove"))
                        }
                    }
                }
            }
            // The background and the bar of the theme, as the other sheets (docs/09).
            .scrollContentBackground(.hidden)
            .background(colors.background)
            .toolbarBackground(colors.bar, for: .navigationBar)
            .toolbarBackgroundVisibility(.visible, for: .navigationBar)
            .toolbarColorScheme(colors.scheme, for: .navigationBar)
            .navigationTitle(Text(verbatim: string("date.sheet.title")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        finish()
                    } label: {
                        Text(verbatim: string("date.cancel"))
                    }
                }
                // No plate of the system under the buttons (docs/09).
                .sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        guard let value = state.value else { return }
                        set(value)
                        finish()
                    } label: {
                        Text(verbatim: string("date.set"))
                    }
                    .disabled(!state.isValid)
                }
                .sharedBackgroundVisibility(.hidden)
            }
        }
        .tint(colors.accent)
        .presentationBackground(colors.background)
    }

    // The bindings are built from closure literals: passing a method reference as the setter made Swift 6.3 crash
    // while emitting its reabstraction thunk.

    @ViewBuilder private var timeRows: some View {
        Toggle(
            isOn: Binding(
                get: { state.time != nil },
                set: { on in state.time = on ? (state.time ?? TaskTime(hour: 9, minute: 0)) : nil })
        ) {
            Text(verbatim: string("date.time"))
        }
        if let time = state.time {
            DatePicker(
                selection: Binding(
                    get: { Self.instant(state.date, time) },
                    set: { picked in
                        let parts = Calendar.gregorianLocal.dateComponents([.hour, .minute], from: picked)
                        state.time = TaskTime(hour: parts.hour ?? 0, minute: parts.minute ?? 0)
                    }),
                displayedComponents: .hourAndMinute
            ) {
                Text(verbatim: string("date.time"))
            }
            .labelsHidden()
        }
    }

    @ViewBuilder private func editor(_ draft: RecurrenceDraft) -> some View {
        Section {
            HStack {
                Text(verbatim: word("recurrence.custom.every", draft.interval))
                TextField(
                    text: Binding(
                        get: { intervalText },
                        set: { text in
                            intervalText = text
                            state.editDraft { $0.interval = Self.number(text) }
                        })
                ) { Text(verbatim: word("recurrence.custom.every", draft.interval)) }
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .foregroundStyle(numberColor(intervalText))
                Picker(
                    selection: Binding(get: { draft.unit }, set: { unit in state.editDraft { $0.unit = unit } })
                ) {
                    ForEach(TaskRecurrence.Unit.allCases, id: \.self) { unit in
                        Text(verbatim: word("recurrence.custom.unit.\(unit.rawValue)", draft.interval)).tag(unit)
                    }
                } label: {
                    Text(verbatim: word("recurrence.custom.every", draft.interval))
                }
                .labelsHidden()
                .fixedSize()
            }
            if draft.unit == .week { weekdays(draft) }
            Picker(
                selection: Binding(get: { draft.afterDone }, set: { on in state.editDraft { $0.afterDone = on } })
            ) {
                Text(verbatim: string("recurrence.custom.from.due")).tag(false)
                Text(verbatim: string("recurrence.custom.from.done")).tag(true)
            } label: {
                Text(verbatim: string("recurrence.custom.from"))
            }
        }
        Section {
            Picker(
                selection: Binding(get: { draft.endKind }, set: { kind in state.editDraft { $0.endKind = kind } })
            ) {
                ForEach(RecurrenceDraft.EndKind.allCases, id: \.self) { kind in
                    Text(verbatim: string("recurrence.custom.ends.\(kind)")).tag(kind)
                }
            } label: {
                Text(verbatim: string("recurrence.custom.ends"))
            }
            switch draft.endKind {
            case .never:
                EmptyView()
            case .onDate:
                DatePicker(
                    selection: Binding(
                        get: { Self.instant(draft.endDate) },
                        set: { picked in
                            if let day = TaskDate(picked, in: .current) { state.editDraft { $0.endDate = day } }
                        }),
                    displayedComponents: .date
                ) {
                    Text(verbatim: string("recurrence.custom.ends.until"))
                }
            case .afterCount:
                HStack {
                    Text(verbatim: string("recurrence.custom.ends.count"))
                    TextField(
                        text: Binding(
                            get: { countText },
                            set: { text in
                                countText = text
                                state.editDraft { $0.endCount = Self.number(text) }
                            })
                    ) { Text(verbatim: string("recurrence.custom.ends.count")) }
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(numberColor(countText))
                    Text(verbatim: word("recurrence.custom.times", draft.endCount)).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// The days of a weekly recurrence as buttons that stay pressed, in the order of the week of the locale.
    private func weekdays(_ draft: RecurrenceDraft) -> some View {
        HStack(spacing: 4) {
            ForEach(MonthGrid.weekdays(firstWeekday: Calendar.current.firstWeekday), id: \.self) { day in
                Toggle(
                    isOn: Binding(
                        get: { draft.weekdays.contains(day) }, set: { _ in state.editDraft { $0.toggle(day) } })
                ) {
                    Text(verbatim: RecurrenceLabel.weekdayName(day)).font(.footnote).frame(maxWidth: .infinity)
                }
                .toggleStyle(.button)
                .accessibilityLabel(Text(verbatim: fullName(day)))
            }
        }
    }

    @ViewBuilder private var summary: some View {
        if let summary = state.summary {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: summary.text)
                if !summary.next.isEmpty {
                    Text(verbatim: String(format: string("recurrence.custom.next"), nextText(summary.next)))
                }
            }
        }
    }

    private func choose(_ choice: RecurrenceQuickChoice) {
        let wasOpen = state.draft != nil
        state.choose(choice)
        if !wasOpen, let draft = state.draft {
            intervalText = String(draft.interval)
            countText = String(draft.endCount)
        }
    }

    private static func number(_ text: String) -> Int { Int(text.trimmingCharacters(in: .whitespaces)) ?? 0 }

    /// A number out of range (or no number) is red until it is fixed; "Set" waits for it.
    private func numberColor(_ text: String) -> Color {
        RecurrenceDraft.numberRange.contains(Self.number(text)) ? .primary : colors.states.danger
    }

    /// The day (at noon, so that a day more or less is never in doubt) or the day and the time as an instant of the
    /// Gregorian calendar in the local time zone (a `TaskDate` is Gregorian; the picker shows it in the calendar of
    /// the user).
    private static func instant(_ day: TaskDate, _ time: TaskTime? = nil) -> Date {
        let parts = DateComponents(
            year: day.year, month: day.month, day: day.day, hour: time?.hour ?? 12, minute: time?.minute ?? 0)
        return Calendar.gregorianLocal.date(from: parts) ?? Date()
    }

    private func fullName(_ day: TaskWeekday) -> String {
        let index = [TaskWeekday.sun, .mon, .tue, .wed, .thu, .fri, .sat].firstIndex(of: day) ?? 0
        var calendar = Calendar.gregorianLocal
        calendar.locale = locale
        return calendar.standaloneWeekdaySymbols[index]
    }

    private func nextText(_ dates: [TaskDate]) -> String {
        dates.map { date in
            Self.instant(date).formatted(.dateTime.day().month(.abbreviated).weekday(.abbreviated).locale(locale))
        }.joined(separator: ", ")
    }
}
#endif
