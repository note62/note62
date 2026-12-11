#if canImport(AppKit)
import AppKit
import Observation
import SwiftUI
import TasksKit

/// The state of the date popover under the caret. The logic (quick choices, time, edit) is in `DatePicking`.
@MainActor
@Observable
final class DatePopupModel {
    var value: DatePickerValue
    var timeText: String
    var allowsRecurrence: Bool
    var focusTime = false
    @ObservationIgnored var today: TaskDate
    @ObservationIgnored var onAccept: (DatePickerValue) -> Void = { _ in }
    @ObservationIgnored var onCancel: () -> Void = {}
    /// Gives the keys back to the text view after a click in the popover.
    @ObservationIgnored var onRefocus: () -> Void = {}

    init(value: DatePickerValue, allowsRecurrence: Bool, today: TaskDate) {
        self.value = value
        self.allowsRecurrence = allowsRecurrence
        self.today = today
        timeText = value.time?.description ?? ""
    }

    /// An empty field is "no time"; text that is not a time blocks the insertion.
    var isTimeValid: Bool {
        timeText.trimmingCharacters(in: .whitespaces).isEmpty || DatePicking.parseTime(timeText) != nil
    }

    func move(days: Int) {
        if let date = value.date.adding(days: days) { value.date = date }
    }

    func move(months: Int) {
        if let date = value.date.adding(months: months) { value.date = date }
    }

    /// A click on a day of the grid: it only selects the day (the confirm button or Enter inserts it).
    func select(_ date: TaskDate) {
        value.date = date
        onRefocus()
    }

    func choose(_ choice: DateQuickChoice) {
        // A quick choice of a day inserts at once, so a time that is not valid blocks it as it blocks `accept()`
        // (the field must not be silently emptied). "No time" and "Cancel" stay available.
        if choice.picksDay, !isTimeValid {
            focusTime = true
            return
        }
        guard let result = choice.apply(to: currentValue, today: today) else {
            onCancel()
            return
        }
        value = result
        timeText = result.time?.description ?? ""
        if choice.picksDay { accept() }
    }

    private var currentValue: DatePickerValue {
        var current = value
        current.time = DatePicking.parseTime(timeText)
        return current
    }

    func accept() {
        guard isTimeValid else {
            focusTime = true
            return
        }
        onAccept(currentValue)
    }
}

/// The month grid: a header with the month and the arrows, the names of the days and six rows of days that take the
/// whole width. A click selects a day; the keys are handled by the text view, which keeps the focus.
private struct MonthGridView: View {
    let model: DatePopupModel
    private let firstWeekday = Calendar.current.firstWeekday

    var body: some View {
        VStack(spacing: 4) {
            header
            HStack(spacing: 0) {
                ForEach(MonthGrid.weekdays(firstWeekday: firstWeekday), id: \.self) { weekday in
                    Text(Self.symbol(of: weekday))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity)
                }
            }
            VStack(spacing: 2) {
                ForEach(
                    Array(MonthGrid.weeks(of: model.value.date, firstWeekday: firstWeekday).enumerated()), id: \.offset
                ) { _, week in
                    HStack(spacing: 2) {
                        ForEach(week, id: \.date) { day in cell(day) }
                    }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 2) {
            Text(Self.title(of: model.value.date))
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            Spacer()
            arrow("chevron.left", "date.previousMonth") {
                model.move(months: -1); model.onRefocus()
            }
            arrow("circle.fill", "date.today", size: 6) { model.select(model.today) }
            arrow("chevron.right", "date.nextMonth") {
                model.move(months: 1); model.onRefocus()
            }
        }
    }

    private func arrow(
        _ symbol: String, _ label: LocalizedStringKey, size: CGFloat = 10, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label, bundle: .module))
    }

    private func cell(_ day: MonthGridDay) -> some View {
        let selected = day.date == model.value.date
        let isToday = day.date == model.today
        return Button {
            model.select(day.date)
        } label: {
            Text("\(day.date.day)")
                .font(.system(size: 12, weight: selected || isToday ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(foreground(day, selected: selected, isToday: isToday))
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 7).fill(Color.accentColor)
                    } else if isToday {
                        RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor, lineWidth: 1.2)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(day.date.description))
    }

    private func foreground(_ day: MonthGridDay, selected: Bool, isToday: Bool) -> Color {
        if selected { return .white }
        if isToday { return .accentColor }
        if !day.inMonth { return Color(nsColor: .tertiaryLabelColor) }
        return day.isWeekend ? Color(nsColor: .secondaryLabelColor) : Color(nsColor: .labelColor)
    }

    private static func title(of day: TaskDate) -> String {
        var calendar = Calendar.gregorianLocal
        calendar.locale = .current
        guard let date = calendar.date(from: DateComponents(year: day.year, month: day.month, day: 1)) else {
            return ""
        }
        let text = date.formatted(.dateTime.month(.wide).year().locale(.current))
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// The one-letter name of the day (P Ú S Č P S N).
    private static func symbol(of weekday: TaskWeekday) -> String {
        let index = [TaskWeekday.sun, .mon, .tue, .wed, .thu, .fri, .sat].firstIndex(of: weekday) ?? 0
        return Calendar.current.veryShortStandaloneWeekdaySymbols[index].uppercased()
    }
}

private struct QuickChip: View {
    let title: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title, bundle: .module)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.primary.opacity(0.07)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// The buttons of the bottom bar: the secondary one is a quiet gray, the primary one (Enter) the accent color.
private struct FooterButtonStyle: ButtonStyle {
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: prominent ? .semibold : .regular))
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .frame(minWidth: 62)
            .padding(.vertical, 5)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(prominent ? Color.accentColor : Color.primary.opacity(0.08))
            )
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

private struct DatePopover: View {
    @Bindable var model: DatePopupModel
    @FocusState private var timeFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 0) {
                QuickChip(title: "date.today") { model.choose(.today) }
                Spacer(minLength: 4)
                QuickChip(title: "date.tomorrow") { model.choose(.tomorrow) }
                Spacer(minLength: 4)
                QuickChip(title: "date.inAWeek") { model.choose(.inAWeek) }
                Spacer(minLength: 4)
                QuickChip(title: "date.nextMonday") { model.choose(.nextMonday) }
            }
            MonthGridView(model: model)
            Divider()
            timeRow
            if model.allowsRecurrence { repeatRow }
            HStack(spacing: 8) {
                Spacer()
                Button {
                    model.onCancel()
                } label: {
                    Text("date.cancel", bundle: .module)
                }
                .buttonStyle(FooterButtonStyle(prominent: false))
                .help(Text("date.hint", bundle: .module))
                Button {
                    model.accept()
                } label: {
                    Text("date.insert", bundle: .module)
                }
                .buttonStyle(FooterButtonStyle(prominent: true))
                .opacity(model.isTimeValid ? 1 : 0.5)
            }
        }
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor)))
        .onChange(of: model.focusTime) { _, wanted in
            if wanted { timeFocused = true }
            model.focusTime = false
        }
        .accessibilityElement(children: .contain)
    }

    private var timeRow: some View {
        HStack(spacing: 8) {
            Text("date.time", bundle: .module).font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(width: 66, alignment: .leading)
            TextField(text: $model.timeText, prompt: Text("date.timePlaceholder", bundle: .module)) { EmptyView() }
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.center)
                .frame(width: 72)
                .focused($timeFocused)
                .foregroundStyle(model.isTimeValid ? Color.primary : Color.red)
                .onSubmit { model.accept() }
                .onKeyPress(.escape) {
                    model.onCancel()
                    return .handled
                }
            if !model.timeText.trimmingCharacters(in: .whitespaces).isEmpty {
                Button {
                    model.choose(.noTime)
                } label: {
                    Text("date.noTime", bundle: .module).font(.system(size: 12))
                }
                .buttonStyle(.link)
            }
            Spacer(minLength: 0)
        }
    }

    private var repeatRow: some View {
        HStack(spacing: 8) {
            Text("date.repeat", bundle: .module).font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(width: 66, alignment: .leading)
            Picker(selection: $model.value.recurrence) {
                ForEach(
                    Array(DatePicking.recurrenceChoices(current: model.value.recurrence).enumerated()), id: \.offset
                ) {
                    Text(Self.title(of: $0.element)).tag($0.element)
                }
            } label: {
                EmptyView()
            }
            .labelsHidden()
            .fixedSize()
            Spacer(minLength: 0)
        }
    }

    private static func title(of recurrence: TaskRecurrence?) -> String {
        switch recurrence {
        case nil: String(localized: "date.repeat.none", bundle: .module)
        case .interval(1, .day): String(localized: "date.repeat.day", bundle: .module)
        case .interval(1, .week): String(localized: "date.repeat.week", bundle: .module)
        case .interval(1, .month): String(localized: "date.repeat.month", bundle: .module)
        case .interval(1, .year): String(localized: "date.repeat.year", bundle: .module)
        case .some(let other): other.token
        }
    }
}

/// The date popover, a subview of the text view that sits under the caret (like the list of suggestions, so it
/// moves with the text and is part of the window).
@MainActor
final class DatePopupView: NSView {
    let model: DatePopupModel
    private let host: NSHostingView<DatePopover>
    static let size = NSSize(width: 300, height: 392)

    init(model: DatePopupModel) {
        self.model = model
        host = NSHostingView(rootView: DatePopover(model: model))
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
        wantsLayer = true
        shadow = NSShadow()
        layer?.shadowOpacity = 0.25
        layer?.shadowRadius = 6
        layer?.shadowOffset = CGSize(width: 0, height: -2)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}
#endif
