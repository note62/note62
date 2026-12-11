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

/// A graphical `NSDatePicker` (calendar only); the keys are handled by the text view, which keeps the focus.
private struct CalendarPicker: NSViewRepresentable {
    let model: DatePopupModel

    func makeNSView(context: Context) -> NSDatePicker {
        let picker = NSDatePicker()
        picker.datePickerStyle = .clockAndCalendar
        picker.datePickerElements = .yearMonthDay
        picker.calendar = .gregorianLocal
        picker.timeZone = .current
        picker.target = context.coordinator
        picker.action = #selector(Coordinator.changed(_:))
        picker.setAccessibilityLabel(String(localized: "date.accessibility.label", bundle: .module))
        return picker
    }

    func updateNSView(_ picker: NSDatePicker, context: Context) {
        context.coordinator.model = model
        let date = Self.date(of: model.value.date)
        if picker.dateValue != date { picker.dateValue = date }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    /// Noon of the day in the time zone of the user.
    static func date(of day: TaskDate) -> Date {
        let components = DateComponents(year: day.year, month: day.month, day: day.day, hour: 12)
        return Calendar.gregorianLocal.date(from: components) ?? Date()
    }

    @MainActor
    final class Coordinator: NSObject {
        var model: DatePopupModel
        init(model: DatePopupModel) { self.model = model }

        @objc func changed(_ sender: NSDatePicker) {
            guard let day = TaskDate(sender.dateValue, in: .current) else { return }
            model.value.date = day
            // The text view takes the keys back.
            sender.window?.makeFirstResponder(sender.superview?.superview.flatMap { Self.textView(in: $0) })
        }

        private static func textView(in view: NSView) -> NSTextView? {
            var current: NSView? = view
            while let candidate = current {
                if let text = candidate as? NSTextView { return text }
                current = candidate.superview
            }
            return nil
        }
    }
}

private struct DatePopover: View {
    @Bindable var model: DatePopupModel
    @FocusState private var timeFocused: Bool

    private static let choices: [(DateQuickChoice, LocalizedStringKey)] = [
        (.today, "date.today"), (.tomorrow, "date.tomorrow"), (.inAWeek, "date.inAWeek"),
        (.nextMonday, "date.nextMonday"), (.noTime, "date.noTime"), (.cancel, "date.cancel"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CalendarPicker(model: model)
                .frame(width: 148, height: 148)
                .frame(maxWidth: .infinity)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 4) {
                ForEach(Self.choices, id: \.0) { choice, title in
                    Button {
                        model.choose(choice)
                    } label: {
                        Text(title, bundle: .module).frame(maxWidth: .infinity)
                    }
                    .controlSize(.small)
                }
            }
            HStack {
                Text("date.time", bundle: .module).font(.caption).foregroundStyle(.secondary)
                TextField(text: $model.timeText, prompt: Text("date.timePlaceholder", bundle: .module)) { EmptyView() }
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 70)
                    .focused($timeFocused)
                    .foregroundStyle(model.isTimeValid ? Color.primary : Color.red)
                    .onSubmit { model.accept() }
                    .onKeyPress(.escape) {
                        model.onCancel()
                        return .handled
                    }
                if model.allowsRecurrence {
                    Spacer(minLength: 4)
                    Text("date.repeat", bundle: .module).font(.caption).foregroundStyle(.secondary)
                    Picker(selection: $model.value.recurrence) {
                        ForEach(
                            Array(DatePicking.recurrenceChoices(current: model.value.recurrence).enumerated()),
                            id: \.offset
                        ) {
                            Text(Self.title(of: $0.element)).tag($0.element)
                        }
                    } label: {
                        EmptyView()
                    }
                    .labelsHidden()
                    .fixedSize()
                    .controlSize(.small)
                }
            }
            Text("date.hint", bundle: .module).font(.caption2).foregroundStyle(.secondary)
        }
        .padding(10)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
        .onChange(of: model.focusTime) { _, wanted in
            if wanted { timeFocused = true }
            model.focusTime = false
        }
        .accessibilityElement(children: .contain)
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
    static let size = NSSize(width: 292, height: 310)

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
