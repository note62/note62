#if canImport(AppKit)
import AppKit
import IconKit
import IconKitUI
import Observation
import SwiftUI
import TasksKit
import ThemeKit

/// The state of the date picker: the editor's popover under the caret and the popover of the due date of a task
/// use the same one. The logic (quick choices, time, edit) is in `DatePicking`.
@MainActor
@Observable
public final class DatePopupModel {
    /// What the buttons at the bottom do: the editor inserts a date, the chip of a task sets or removes it.
    public enum Mode: Sendable {
        case insert
        case edit(canRemove: Bool)
    }

    /// With the custom recurrence editor open, its summary and the next dates follow the value, so the panel may
    /// change its height.
    public var value: DatePickerValue {
        didSet { if draft != nil, value != oldValue { onLayoutChange() } }
    }
    public var timeText: String
    public var allowsRecurrence: Bool
    /// False for a date without a time of the day (a date property of a note): the time row is hidden and the
    /// result never has a time.
    public var allowsTime: Bool
    public var mode: Mode
    /// The custom recurrence editor, open when "Custom…" was chosen or the recurrence is not a quick choice.
    public internal(set) var draft: RecurrenceDraft?
    /// The fields of the custom editor as typed: the interval, the count of an end after N times, the last day.
    public internal(set) var intervalText = ""
    public internal(set) var countText = ""
    public internal(set) var endDateText = ""
    var focusTime = false
    /// The panel changed its height (the custom editor opened or closed, a row came or went).
    @ObservationIgnored public var onLayoutChange: () -> Void = {}
    @ObservationIgnored public var today: TaskDate
    /// The locale of the person: the time is shown and typed the way it writes it (12 or 24 hours), the day is
    /// named for VoiceOver in its language. What is inserted into the note stays `YYYY-MM-DD HH:MM`.
    @ObservationIgnored public var locale: Locale
    @ObservationIgnored public var onAccept: (DatePickerValue) -> Void = { _ in }
    @ObservationIgnored public var onCancel: () -> Void = {}
    @ObservationIgnored public var onRemove: () -> Void = {}
    /// Gives the keys back to the text view after a click in the popover.
    @ObservationIgnored public var onRefocus: () -> Void = {}

    public init(
        value: DatePickerValue, allowsRecurrence: Bool = false, allowsTime: Bool = true, today: TaskDate,
        mode: Mode = .insert, locale: Locale = .current
    ) {
        self.value = value
        self.allowsRecurrence = allowsRecurrence
        self.allowsTime = allowsTime
        self.today = today
        self.mode = mode
        self.locale = locale
        timeText = allowsTime ? value.time?.formatted(locale: locale) ?? "" : ""
        if RecurrenceQuickChoice.choice(for: value.recurrence) == .custom { openDraft() }
    }

    /// The time in the field as a time of the day; nil for an empty field and for text that is not a time.
    public var typedTime: TaskTime? { TaskTime.parse(localized: timeText, locale: locale) }

    /// An example of a time in the form of the locale, for the empty field.
    public var timeExample: String { TaskTime(hour: 9, minute: 30)?.formatted(locale: locale) ?? "" }

    /// An empty field is "no time"; text that is not a time blocks the insertion.
    public var isTimeValid: Bool {
        !allowsTime || timeText.trimmingCharacters(in: .whitespaces).isEmpty || typedTime != nil
    }

    public func move(days: Int) {
        if let date = value.date.adding(days: days) { value.date = date }
    }

    public func move(months: Int) {
        if let date = value.date.adding(months: months) { value.date = date }
    }

    /// A click on a day of the grid: it only selects the day (the confirm button or Enter inserts it).
    public func select(_ date: TaskDate) {
        value.date = date
        onRefocus()
    }

    public func choose(_ choice: DateQuickChoice) {
        // A quick choice of a day inserts at once, so a time that is not valid blocks it as it blocks `accept()`
        // (the field must not be silently emptied). "No time" and "Cancel" stay available.
        if choice.picksDay, !isTimeValid {
            focusTime = true
            return
        }
        if choice.picksDay, !isRecurrenceValid { return }
        guard let result = choice.apply(to: currentValue, today: today) else {
            onCancel()
            return
        }
        value = result
        timeText = result.time?.formatted(locale: locale) ?? ""
        if choice.picksDay { accept() }
    }

    private var currentValue: DatePickerValue {
        var current = value
        current.time = allowsTime ? typedTime : nil
        return current
    }

    public func accept() {
        guard isTimeValid else {
            focusTime = true
            return
        }
        guard isRecurrenceValid else { return }
        onAccept(currentValue)
    }
}

/// The colors of the date picker. The editor builds them from the tokens of its style, the app from the palette of
/// its window; the buttons share `AppButtonStyle` with the rest of the app.
public struct DatePanelPalette: Sendable {
    public var background: Color
    public var text: Color
    public var muted: Color
    public var faint: Color
    public var accent: Color
    public var border: Color
    /// The field of the time.
    public var field: Color
    public var fieldBorder: Color
    public var danger: Color
    public var buttons: AppButtonColors

    public init(
        background: Color, text: Color, muted: Color, faint: Color, accent: Color, border: Color, field: Color,
        fieldBorder: Color, danger: Color, buttons: AppButtonColors
    ) {
        self.background = background
        self.text = text
        self.muted = muted
        self.faint = faint
        self.accent = accent
        self.border = border
        self.field = field
        self.fieldBorder = fieldBorder
        self.danger = danger
        self.buttons = buttons
    }

    /// A rounded rectangle on the scale of the theme (docs/14).
    func rect(_ standard: CGFloat) -> RoundedRectangle { buttons.corners.rect(standard) }

    /// The colors from the tokens of a theme. `dialog.bg` and `field.*` are used where the theme sets them and its texts
    /// read on them.
    /// - Parameter isDialog: a window of its own, not a bar of the note.
    public init(tokens: ResolvedTokens, isDialog: Bool = true) {
        let text = tokens[.text].color
        func reads(_ colors: [ColorToken], on ground: RGBA) -> Bool {
            colors.allSatisfy { Contrast.ratio(tokens[$0].composited(over: ground), ground) >= Contrast.aaNormalText }
        }
        let page = tokens[.background].withAlpha(1)
        let dialog = tokens[.dialogBG].composited(over: page)
        let ownDialog = isDialog && tokens.sets(.dialogBG) && reads([.text, .textMuted], on: dialog)
        let ground = ownDialog ? dialog : tokens[.chrome].composited(over: page)
        let fieldFill = tokens[.fieldBG].composited(over: ground)
        let ownField = tokens.sets(.fieldBG) && reads([.text], on: fieldFill)
        self.init(
            background: ownDialog ? dialog.color : tokens[.chrome].color, text: text, muted: tokens[.textMuted].color,
            faint: tokens[.syntaxMarker].color, accent: tokens[.accent].color, border: tokens[.border].color,
            field: ownField ? fieldFill.color : text.opacity(0.06),
            fieldBorder: tokens[tokens.sets(.fieldBorder) ? .fieldBorder : .border].color,
            danger: tokens[.accent].color, buttons: AppButtonColors(tokens: tokens))
    }
}

/// The month grid: a header with the month and the arrows, the names of the days and six rows of days that take the
/// whole width. A click selects a day; the keys are handled by the text view, which keeps the focus. Weekends look
/// like other days; only the days of the other months are faint, today is a colored number, the chosen day a filled
/// rounded square in the accent.
private struct MonthGridView: View {
    let model: DatePopupModel
    let palette: DatePanelPalette
    private let firstWeekday = Calendar.current.firstWeekday

    var body: some View {
        VStack(spacing: 4) {
            header
            HStack(spacing: 0) {
                ForEach(MonthGrid.weekdays(firstWeekday: firstWeekday), id: \.self) { weekday in
                    Text(Self.symbol(of: weekday, locale: model.locale))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.faint)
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
            Text(Self.title(of: model.value.date, locale: model.locale))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.text)
                .lineLimit(1)
            Spacer()
            arrow(.chevronLeft, "date.previousMonth") {
                model.move(months: -1)
                model.onRefocus()
            }
            arrow(.chevronRight, "date.nextMonth") {
                model.move(months: 1)
                model.onRefocus()
            }
        }
    }

    private func arrow(_ symbol: AppIcon, _ label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            AppIconView(symbol, size: 11)
                .foregroundStyle(palette.muted)
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(label, bundle: .module))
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
                    if selected { palette.rect(7).fill(palette.accent) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(day.date.fullText(locale: model.locale)))
    }

    private func foreground(_ day: MonthGridDay, selected: Bool, isToday: Bool) -> Color {
        if selected { return .white }
        if isToday { return palette.accent }
        return day.inMonth ? palette.text : palette.faint
    }

    private static func title(of day: TaskDate, locale: Locale) -> String {
        var calendar = Calendar.gregorianLocal
        calendar.locale = locale
        guard let date = calendar.date(from: DateComponents(year: day.year, month: day.month, day: 1)) else {
            return ""
        }
        let text = date.formatted(.dateTime.month(.wide).year().locale(locale))
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// The one-letter name of the day (P Ú S Č P S N).
    private static func symbol(of weekday: TaskWeekday, locale: Locale) -> String {
        let index = [TaskWeekday.sun, .mon, .tue, .wed, .thu, .fri, .sat].firstIndex(of: weekday) ?? 0
        var calendar = Calendar.current
        calendar.locale = locale
        return calendar.veryShortStandaloneWeekdaySymbols[index].uppercased()
    }
}

/// The column of the labels of the date picker and of the editor of the recurrence under it: one width for both.
enum DateLabelColumn {
    static let keys = [
        "date.time", "date.repeat", "recurrence.custom.from", "recurrence.custom.ends",
        "recurrence.custom.ends.until", "recurrence.custom.ends.count",
    ]

    static var width: CGFloat { width(of: labels()) }

    /// Every label the column shows; the one before the number of the repeat in all its forms, so that the column does
    /// not change its width with the number.
    static func labels(bundle: Bundle = .module, language: String? = nil) -> [String] {
        keys.map { bundle.localizedString(forKey: $0, value: nil, table: nil) }
            + [1, 2, 5].map {
                RecurrenceLabel.word("recurrence.custom.every", for: $0, bundle: bundle, language: language)
            }
    }

    static func width(of labels: [String]) -> CGFloat {
        LabelColumn.width(of: labels, size: 12, least: 52, most: 84)
    }
}

/// The date picker (docs/07, "Výběr data a času"): the quick choices in a 2×2 grid, the calendar, a form with the
/// time and the repeat in a column of labels, and the buttons at the bottom. The one component of the popover of
/// the editor and of the popover of the due date of a task; it is as wide as its calendar, or as its longest row.
public struct DatePickerPanel: View {
    /// The width of the whole panel in the language of the app.
    public static var width: CGFloat {
        DatePickerWidth.width(labelColumn: DateLabelColumn.width) {
            Bundle.module.localizedString(forKey: $0, value: nil, table: nil)
        }
    }

    @Bindable var model: DatePopupModel
    let palette: DatePanelPalette
    /// Draws its own solid background and outline (the popover of the editor); the system popover has its own.
    let framed: Bool
    /// Handles the keys itself (arrows, Page Up and Down, Return, Escape): in a popover that holds the focus. The
    /// editor keeps the focus in its text view and sends the keys.
    let capturesKeys: Bool
    @FocusState private var timeFocused: Bool
    @FocusState private var panelFocused: Bool

    public init(model: DatePopupModel, palette: DatePanelPalette, framed: Bool = false, capturesKeys: Bool = false) {
        self.model = model
        self.palette = palette
        self.framed = framed
        self.capturesKeys = capturesKeys
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            quickChoices
            MonthGridView(model: model, palette: palette)
            if model.allowsTime || model.allowsRecurrence {
                ThinDivider(color: palette.border)
                form
            }
            footer
        }
        .padding(DatePickerWidth.margin)
        .frame(width: Self.width)
        .background(framed ? palette.background : .clear)
        .clipShape(palette.rect(framed ? 10 : 0))
        .overlay(palette.rect(10).strokeBorder(framed ? palette.border : .clear))
        .onChange(of: model.focusTime) { _, wanted in
            if wanted { timeFocused = true }
            model.focusTime = false
        }
        .focusable(capturesKeys)
        .focused($panelFocused)
        .focusEffectDisabled()
        .onAppear { if capturesKeys { panelFocused = true } }
        .onKeyPress(.leftArrow) { key { model.move(days: -1) } }
        .onKeyPress(.rightArrow) { key { model.move(days: 1) } }
        .onKeyPress(.upArrow) { key { model.move(days: -7) } }
        .onKeyPress(.downArrow) { key { model.move(days: 7) } }
        .onKeyPress(.pageUp) { key { model.move(months: -1) } }
        .onKeyPress(.pageDown) { key { model.move(months: 1) } }
        .onKeyPress(.return) { key { model.accept() } }
        .onKeyPress(.escape) { key { model.onCancel() } }
        .accessibilityElement(children: .contain)
    }

    /// Runs a key command when the panel handles keys itself.
    private func key(_ action: () -> Void) -> KeyPress.Result {
        guard capturesKeys, !timeFocused else { return .ignored }
        action()
        return .handled
    }

    private var buttonStyle: AppButtonStyle { AppButtonStyle(.secondary, colors: palette.buttons) }

    private var quickChoices: some View {
        Grid(horizontalSpacing: 6, verticalSpacing: 6) {
            GridRow {
                quick("date.today", .today)
                quick("date.tomorrow", .tomorrow)
            }
            GridRow {
                quick("date.inAWeek", .inAWeek)
                quick("date.nextMonday", .nextMonday)
            }
        }
    }

    private func quick(_ title: LocalizedStringKey, _ choice: DateQuickChoice) -> some View {
        Button {
            model.choose(choice)
        } label: {
            Text(title, bundle: .module).frame(maxWidth: .infinity)
        }
        .buttonStyle(buttonStyle)
    }

    /// The labels in one column, the controls next to them, all as high as a button.
    @ViewBuilder
    private var form: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
            if model.allowsTime {
                GridRow {
                    label("date.time")
                    HStack(spacing: 6) {
                        timeField
                        Button {
                            model.choose(.noTime)
                        } label: {
                            Text("date.noTime", bundle: .module)
                        }
                        .buttonStyle(buttonStyle)
                        .disabled(model.timeText.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            if model.allowsRecurrence {
                GridRow {
                    label("date.repeat")
                    repeatMenu
                }
            }
        }
        if model.allowsRecurrence {
            RecurrenceEditorView(model: model, palette: palette, buttonStyle: buttonStyle)
        }
    }

    private func label(_ key: LocalizedStringKey) -> some View {
        Text(key, bundle: .module)
            .font(.system(size: 12))
            .foregroundStyle(palette.muted)
            .frame(width: DateLabelColumn.width, alignment: .leading)
    }

    private var timeField: some View {
        TextField(text: $model.timeText, prompt: Text(verbatim: model.timeExample)) { EmptyView() }
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(model.isTimeValid ? palette.text : palette.danger)
            .frame(width: 64, height: AppButtonStyle.height)
            .background(palette.rect(AppButtonStyle.radius).fill(palette.field))
            .overlay(palette.rect(AppButtonStyle.radius).strokeBorder(palette.fieldBorder))
            .focused($timeFocused)
            .onSubmit { model.accept() }
            .onKeyPress(.escape) {
                model.onCancel()
                return .handled
            }
    }

    private func repeatToggle(_ choice: RecurrenceQuickChoice) -> some View {
        Toggle(
            Self.title(of: choice),
            isOn: Binding(
                get: { model.recurrenceChoice == choice },
                set: { if $0 { model.chooseRecurrence(choice) } }))
    }

    private var repeatMenu: some View {
        Menu {
            // Sections, not raw dividers: the menu draws a separator between them (docs/09).
            Section { repeatToggle(.none) }
            Section {
                ForEach([RecurrenceQuickChoice.daily, .weekdays, .weekly, .monthly, .yearly], id: \.self) {
                    repeatToggle($0)
                }
            }
            Section { repeatToggle(.custom) }
        } label: {
            HStack(spacing: 5) {
                Text(Self.title(of: model.recurrenceChoice))
                AppIconView(.chevronDown, size: 9)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(buttonStyle)
        .fixedSize()
    }

    var footer: some View {
        HStack(spacing: 6) {
            if case .edit(let canRemove) = model.mode, canRemove {
                Button {
                    model.onRemove()
                } label: {
                    Text("date.remove", bundle: .module)
                }
                .buttonStyle(AppButtonStyle(.text, colors: palette.buttons))
            }
            Spacer(minLength: 0)
            Button {
                model.onCancel()
            } label: {
                Text("date.cancel", bundle: .module)
            }
            .buttonStyle(buttonStyle)
            .help(Text("date.hint", bundle: .module))
            Button {
                model.accept()
            } label: {
                Text(confirmTitle, bundle: .module)
            }
            .buttonStyle(AppButtonStyle(.primary, colors: palette.buttons))
            .opacity(model.isTimeValid && model.isRecurrenceValid ? 1 : 0.5)
        }
    }

    private var confirmTitle: LocalizedStringKey {
        if case .edit = model.mode { return "date.set" }
        return "date.insert"
    }

    private static func title(of choice: RecurrenceQuickChoice) -> String {
        Bundle.module.localizedString(forKey: "recurrence.quick.\(choice)", value: nil, table: nil)
    }
}

/// A view whose origin is at the top left, the document of the scroll view of the popover (it starts at the top).
private final class TopLeftView: NSView {
    override var isFlipped: Bool { true }
}

/// The date popover, a subview of the text view that sits under the caret (like the list of suggestions, so it
/// moves with the text and is part of the window).
@MainActor
final class DatePopupView: NSView, EditorFloatingPanel {
    let model: DatePopupModel
    private let host: NSHostingView<DatePickerPanel>
    private let scroll = NSScrollView()
    /// The height of the whole panel; the view is lower when the editor is (the rest scrolls).
    private(set) var contentHeight: CGFloat

    /// Measures the panel again after its content changed (the custom recurrence editor opened or closed).
    func remeasure() {
        host.frame.size.height = 2000
        host.layoutSubtreeIfNeeded()
        contentHeight = host.fittingSize.height
        host.frame = NSRect(x: 0, y: 0, width: DatePickerPanel.width, height: contentHeight)
        scroll.documentView?.frame = host.frame
    }

    init(model: DatePopupModel, palette: DatePanelPalette) {
        self.model = model
        host = NSHostingView(rootView: DatePickerPanel(model: model, palette: palette, framed: true))
        host.frame = NSRect(x: 0, y: 0, width: DatePickerPanel.width, height: 500)
        contentHeight = host.fittingSize.height
        super.init(frame: NSRect(x: 0, y: 0, width: DatePickerPanel.width, height: contentHeight))
        host.frame = NSRect(x: 0, y: 0, width: DatePickerPanel.width, height: contentHeight)
        scroll.frame = bounds
        scroll.autoresizingMask = [.width, .height]
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        scroll.verticalScrollElasticity = .none
        scroll.horizontalScrollElasticity = .none
        scroll.hasHorizontalScroller = false
        scroll.scrollerStyle = .overlay
        let document = TopLeftView(frame: host.frame)
        document.addSubview(host)
        scroll.documentView = document
        addSubview(scroll)
        wantsLayer = true
        shadow = NSShadow()
        layer?.shadowOpacity = 0.25
        layer?.shadowRadius = 6
        layer?.shadowOffset = CGSize(width: 0, height: -2)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func resetCursorRects() {
        addArrowCursorRect()
    }

    /// Makes the view at most `maxHeight` high, so a small editor does not clip the lower controls: the panel
    /// scrolls instead (scrolled to the top when it is made lower).
    func fit(maxHeight: CGFloat) {
        let height = min(contentHeight, maxHeight)
        scroll.hasVerticalScroller = contentHeight > height
        guard abs(frame.height - height) > 0.5 else { return }
        setFrameSize(NSSize(width: frame.width, height: height))
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        scroll.hasVerticalScroller = contentHeight > height
    }
}
#endif
