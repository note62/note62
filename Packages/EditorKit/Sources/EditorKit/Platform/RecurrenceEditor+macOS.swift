#if canImport(AppKit)
import AppKit
import IconKit
import IconKitUI
import SwiftUI
import TasksKit
import ThemeKit

// The Repeat row of the date picker and its custom editor (docs/07, "Výběr data a času v editoru"). The logic is in
// `RecurrenceQuickChoice` and `RecurrenceDraft`; the model keeps the draft and the typed numbers.

extension DatePopupModel {
    /// The quick choice the Repeat row shows.
    public var recurrenceChoice: RecurrenceQuickChoice {
        draft != nil ? .custom : RecurrenceQuickChoice.choice(for: value.recurrence)
    }

    /// The custom editor holds a recurrence that can be written (numbers in range, a last day that exists).
    public var isRecurrenceValid: Bool {
        guard let draft else { return true }
        return draft.recurrence != nil
            && (draft.endKind != .onDate || TaskDate.parse(localized: endDateText, locale: locale) != nil)
    }

    /// A quick choice: "Custom…" opens the editor with the current recurrence (or every week), the others set
    /// their recurrence and close it.
    public func chooseRecurrence(_ choice: RecurrenceQuickChoice) {
        if choice == .custom {
            if draft == nil { openDraft() }
        } else {
            draft = nil
            value.recurrence = choice.recurrence
        }
        onLayoutChange()
    }

    func openDraft() {
        let opened = RecurrenceDraft(value.recurrence, start: value.date)
        draft = opened
        intervalText = String(opened.interval)
        countText = String(opened.endCount)
        endDateText = opened.endDate.numericText(locale: locale)
        value.recurrence = opened.recurrence
    }

    /// Changes the draft and writes its recurrence into the value (an invalid one leaves the last valid value;
    /// `isRecurrenceValid` blocks the insertion).
    public func editDraft(_ change: (inout RecurrenceDraft) -> Void) {
        guard var current = draft else { return }
        let before = current
        change(&current)
        draft = current
        if let recurrence = current.recurrence { value.recurrence = recurrence }
        if before.unit != current.unit || before.endKind != current.endKind { onLayoutChange() }
    }

    public func setIntervalText(_ text: String) {
        intervalText = text
        editDraft { $0.interval = Int(text.trimmingCharacters(in: .whitespaces)) ?? 0 }
    }

    public func setCountText(_ text: String) {
        countText = text
        editDraft { $0.endCount = Int(text.trimmingCharacters(in: .whitespaces)) ?? 0 }
    }

    public func setEndDateText(_ text: String) {
        endDateText = text
        guard let date = TaskDate.parse(localized: text, locale: locale) else { return }
        editDraft { $0.endDate = date }
    }

    /// The localized summary of the recurrence and its next three dates after the chosen day.
    var recurrenceSummary: (text: String, next: [TaskDate])? {
        guard let recurrence = value.recurrence else { return nil }
        return (RecurrenceLabel.text(for: recurrence), recurrence.preview(after: value.date))
    }
}

/// A row of options drawn from the palette like the segmented control of the app (`AppSegmentedControl`), which
/// the package cannot use; `multiple` lets several be on (the days of the week).
private struct PanelSegments<Value: Hashable>: View {
    struct Option {
        let value: Value
        let title: String
        /// The help and the VoiceOver label; the title when nil.
        var label: String?
    }

    let options: [Option]
    let isOn: (Value) -> Bool
    let toggle: (Value) -> Void
    let palette: DatePanelPalette

    var body: some View {
        HStack(spacing: 1) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                let selected = isOn(option.value)
                Button {
                    toggle(option.value)
                } label: {
                    Text(verbatim: option.title)
                        .font(.system(size: 11, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Color.white : palette.text)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 20)
                        .background {
                            if selected { RoundedRectangle(cornerRadius: 5).fill(palette.accent) }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text(verbatim: option.label ?? option.title))
                .accessibilityLabel(Text(verbatim: option.label ?? option.title))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7).fill(palette.field))
        .accessibilityElement(children: .contain)
    }
}

/// The custom recurrence editor under the Repeat row: interval and unit, the days of a weekly recurrence, the start
/// (due date or completion), the end, and the summary with the next three dates.
struct RecurrenceEditorView: View {
    @Bindable var model: DatePopupModel
    let palette: DatePanelPalette
    let buttonStyle: AppButtonStyle

    private func string(_ key: String) -> String { Bundle.module.localizedString(forKey: key, value: nil, table: nil) }

    /// A word beside a number field in the form for the number.
    private func word(_ key: String, _ count: Int) -> String { RecurrenceLabel.word(key, for: count) }

    var body: some View {
        if let draft = model.draft {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    label(text: word("recurrence.custom.every", draft.interval))
                    numberField(Binding(get: { model.intervalText }, set: { model.setIntervalText($0) }))
                    unitMenu(draft)
                }
                if draft.unit == .week { weekdayRow(draft) }
                HStack(spacing: 6) {
                    label("recurrence.custom.from")
                    PanelSegments(
                        options: [
                            .init(value: false, title: string("recurrence.custom.from.due")),
                            .init(value: true, title: string("recurrence.custom.from.done")),
                        ],
                        isOn: { $0 == draft.afterDone }, toggle: { on in model.editDraft { $0.afterDone = on } },
                        palette: palette)
                }
                HStack(spacing: 6) {
                    label("recurrence.custom.ends")
                    PanelSegments(
                        options: RecurrenceDraft.EndKind.allCases.map { kind in
                            .init(value: kind, title: string("recurrence.custom.ends.\(kind)"))
                        },
                        isOn: { $0 == draft.endKind }, toggle: { kind in model.editDraft { $0.endKind = kind } },
                        palette: palette)
                }
                endField(draft)
            }
        }
        if let summary = model.recurrenceSummary, model.draft != nil {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: summary.text)
                    .foregroundStyle(palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                if !summary.next.isEmpty {
                    Text(verbatim: String(format: string("recurrence.custom.next"), nextText(summary.next)))
                        .foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.system(size: 11))
        }
    }

    private func label(_ key: String) -> some View { label(text: string(key)) }

    private func label(text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 12))
            .foregroundStyle(palette.muted)
            .frame(width: DateLabelColumn.width, alignment: .leading)
    }

    // The bindings are built from closure literals at the call site: passing a method
    // reference as the setter made Swift 6.3 crash while emitting its reabstraction thunk.
    private func numberField(_ text: Binding<String>) -> some View {
        TextField(text: text) { EmptyView() }
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(
                Int(text.wrappedValue.trimmingCharacters(in: .whitespaces)).map {
                    RecurrenceDraft.numberRange.contains($0)
                } == true ? palette.text : palette.danger
            )
            .frame(width: 44, height: AppButtonStyle.height)
            .background(RoundedRectangle(cornerRadius: AppButtonStyle.radius).fill(palette.field))
            .overlay(RoundedRectangle(cornerRadius: AppButtonStyle.radius).strokeBorder(palette.fieldBorder))
            .onSubmit { model.accept() }
    }

    private func unitMenu(_ draft: RecurrenceDraft) -> some View {
        Menu {
            ForEach(TaskRecurrence.Unit.allCases, id: \.self) { choice in
                Toggle(
                    word("recurrence.custom.unit.\(choice.rawValue)", draft.interval),
                    isOn: Binding(
                        get: { draft.unit == choice }, set: { if $0 { model.editDraft { $0.unit = choice } } }))
            }
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: word("recurrence.custom.unit.\(draft.unit.rawValue)", draft.interval))
                AppIconView(.chevronDown, size: 9)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(buttonStyle)
        .fixedSize()
    }

    private func weekdayRow(_ draft: RecurrenceDraft) -> some View {
        let days = MonthGrid.weekdays(firstWeekday: Calendar.current.firstWeekday)
        return PanelSegments(
            options: days.map { day in .init(value: day, title: RecurrenceLabel.weekdayName(day), label: fullName(day))
            },
            isOn: { draft.weekdays.contains($0) }, toggle: { day in model.editDraft { $0.toggle(day) } },
            palette: palette)
    }

    @ViewBuilder
    private func endField(_ draft: RecurrenceDraft) -> some View {
        switch draft.endKind {
        case .never:
            EmptyView()
        case .onDate:
            HStack(spacing: 6) {
                label("recurrence.custom.ends.until")
                TextField(text: Binding(get: { model.endDateText }, set: { model.setEndDateText($0) })) { EmptyView() }
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.center)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(model.isRecurrenceValid ? palette.text : palette.danger)
                    .frame(width: 110, height: AppButtonStyle.height)
                    .background(RoundedRectangle(cornerRadius: AppButtonStyle.radius).fill(palette.field))
                    .overlay(RoundedRectangle(cornerRadius: AppButtonStyle.radius).strokeBorder(palette.fieldBorder))
                    .onSubmit { model.accept() }
            }
        case .afterCount:
            HStack(spacing: 6) {
                label("recurrence.custom.ends.count")
                numberField(Binding(get: { model.countText }, set: { model.setCountText($0) }))
                Text(verbatim: word("recurrence.custom.times", draft.endCount))
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
            }
        }
    }

    private func fullName(_ day: TaskWeekday) -> String {
        let index = [TaskWeekday.sun, .mon, .tue, .wed, .thu, .fri, .sat].firstIndex(of: day) ?? 0
        var calendar = Calendar.current
        calendar.locale = model.locale
        return calendar.standaloneWeekdaySymbols[index]
    }

    private func nextText(_ dates: [TaskDate]) -> String {
        dates.compactMap { date in
            date.instant?.formatted(
                Date.FormatStyle(locale: model.locale, calendar: Calendar(identifier: .gregorian), timeZone: .gmt).day()
                    .month(.abbreviated).weekday(.abbreviated))
        }.joined(separator: ", ")
    }
}
#endif
