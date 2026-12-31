import EditorKit
import SharedUI
import SwiftUI
import TasksKit
import ThemeKit
import UIKit
import ViewsKit

/// The calendar of tasks (docs/18): on a wide window of the iPad a month of days with their tasks and the tasks
/// without a date beside it, otherwise (the iPhone) the days of a month to choose from and the list of the chosen
/// day. A task moves by a long press and drag, by "Move to Date…" in its menu and by an accessibility action.
struct ViewCalendarContent: View {
    let model: ViewPanelModel
    let calendar: CalendarModel
    let open: (String, Int?) -> Void
    @State private var move: CalendarMove?
    @Environment(\.calendar) private var regionCalendar
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.themePalette) private var palette

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                header
                if isWide(proxy.size.width) {
                    CalendarMonthGrid(model: model, calendar: calendar, actions: actions)
                } else {
                    CalendarDayList(model: model, calendar: calendar, actions: actions)
                }
            }
        }
        .task(id: regionCalendar) { await model.use(calendar: regionCalendar) }
        .sheet(item: $move) { move in
            DateSheet(value: move.value, allowsRecurrence: false, colors: palette.onDialog().dateSheetColors) { value in
                let due = TaskDue(date: value.date, time: value.time)
                Task { await model.moveEntry(move.entryID, snapshot: move.snapshot, to: due) }
            }
        }
    }

    private func isWide(_ width: CGFloat) -> Bool {
        UIDevice.current.userInterfaceIdiom == .pad && width >= 700 && !textSize.isAccessibilitySize
    }

    private var actions: CalendarActions {
        CalendarActions(
            open: open,
            startMove: { entry in
                // The snapshot is taken now: a note that changes while the date is picked refuses the move.
                move = CalendarMove(
                    entryID: entry.id, snapshot: model.dragSnapshot(),
                    value: DatePickerValue(date: entry.due?.date ?? model.chosenDay, time: entry.due?.time))
            })
    }

    private var header: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(CalendarText.title(model.month, in: model.calendar))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                stepButton(.chevronLeft, "Previous Month", -1)
                Button("Today") { Task { await model.showCurrentMonth() } }
                    .buttonStyle(AppButtonStyle(.secondary, palette: palette))
                    .frame(minHeight: 44)
                stepButton(.chevronRight, "Next Month", 1)
            }
            Toggle("Show Done", isOn: $model.showsFinishedTasks)
                .font(.subheadline)
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stepButton(_ icon: AppIcon, _ label: LocalizedStringKey, _ offset: Int) -> some View {
        Button {
            Task { await model.showMonth(offset: offset) }
        } label: {
            AppIconView(icon).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }
}

/// What the tasks of the calendar can do.
private struct CalendarActions {
    let open: (String, Int?) -> Void
    let startMove: (CalendarEntry) -> Void
}

/// The task whose date is being picked.
private struct CalendarMove: Identifiable {
    let entryID: String
    let snapshot: UUID
    let value: DatePickerValue
    var id: String { entryID }
}

@MainActor
private enum CalendarText {
    static func title(_ month: TaskDate, in calendar: Calendar) -> String {
        CalendarMonths.text(month, .dateTime.month(.wide).year(), in: calendar, locale: .current)
    }

    static func weekday(_ day: TaskDate, in calendar: Calendar) -> String {
        CalendarMonths.text(day, .dateTime.weekday(.abbreviated), in: calendar, locale: .current)
    }

    static func day(_ day: TaskDate, in calendar: Calendar) -> String {
        CalendarMonths.text(day, .dateTime.weekday(.wide).day().month(.wide), in: calendar, locale: .current)
    }

    static func weeks(_ calendar: CalendarModel) -> [[CalendarDay]] {
        stride(from: 0, to: calendar.days.count, by: 7).map {
            Array(calendar.days[$0..<min($0 + 7, calendar.days.count)])
        }
    }

    /// What VoiceOver reads for a day of the grid.
    static func spoken(_ day: CalendarDay, in calendar: Calendar) -> String {
        var parts = [self.day(day.date, in: calendar)]
        if day.isToday { parts.append(String(localized: "Today")) }
        if !day.entries.isEmpty { parts.append(String(localized: "\(day.entries.count) tasks")) }
        if day.dailyNote != nil { parts.append(String(localized: "Has a daily note")) }
        return parts.joined(separator: ", ")
    }
}

private struct WeekdayHeader: View {
    let model: ViewPanelModel
    let days: [CalendarDay]
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(spacing: 0) {
            ForEach(days.prefix(7), id: \.date) { day in
                Text(CalendarText.weekday(day.date, in: model.calendar))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.muted)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.bottom, 4)
        .accessibilityHidden(true)
    }
}

/// The number of a day, on a filled circle for today.
private struct DayNumber: View {
    let model: ViewPanelModel
    let day: CalendarDay
    @Environment(\.themePalette) private var palette

    var body: some View {
        Text(verbatim: CalendarMonths.number(of: day.date, in: model.calendar).formatted())
            .font(.subheadline.weight(day.isToday ? .bold : .regular))
            .foregroundStyle(
                day.isToday
                    ? palette.calendarToday.label
                    : (model.isInShownMonth(day.date) ? palette.text : palette.muted)
            )
            .padding(4)
            .frame(minWidth: 30, minHeight: 30)
            .background(day.isToday ? palette.calendarToday.fill : .clear, in: Circle())
    }
}

/// A day that takes a dragged task.
private struct DayDrop: ViewModifier {
    let model: ViewPanelModel
    let date: TaskDate
    @State private var isTargeted = false
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        content
            .background(isTargeted ? palette.accent.opacity(0.14) : .clear)
            .dropDestination(for: ViewDragItem.self) { items, _ in
                guard let item = items.first else { return false }
                Task { await model.moveEntry(item.id, fromVault: item.vault, snapshot: item.snapshot, toDay: date) }
                return true
            } isTargeted: {
                isTargeted = $0
            }
    }
}

// MARK: - Days and the list of one day

private struct CalendarDayList: View {
    let model: ViewPanelModel
    let calendar: CalendarModel
    let actions: CalendarActions
    @Environment(\.themePalette) private var palette

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                days
                ThinDivider(palette: palette)
                if let day = calendar.day(model.chosenDay) { chosen(day) }
                Text("No due date")
                    .font(.headline)
                    .padding(.top, 12)
                    .accessibilityAddTraits(.isHeader)
                ForEach(calendar.undated, id: \.id) { entry in
                    CalendarEntryRow(model: model, entry: entry, actions: actions)
                }
                if calendar.undated.isEmpty {
                    Text("Every open task has a date.").font(.subheadline).foregroundStyle(palette.muted)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
    }

    private var days: some View {
        VStack(spacing: 2) {
            WeekdayHeader(model: model, days: calendar.days)
            ForEach(CalendarText.weeks(calendar), id: \.first?.date) { week in
                HStack(spacing: 0) {
                    ForEach(week, id: \.date) { day in dayButton(day) }
                }
            }
        }
    }

    private func dayButton(_ day: CalendarDay) -> some View {
        let isChosen = day.date == model.chosenDay
        return Button {
            model.selectedDay = day.date
        } label: {
            VStack(spacing: 2) {
                DayNumber(model: model, day: day)
                // A dot for tasks, a ring for the daily note.
                HStack(spacing: 3) {
                    if !day.entries.isEmpty { Circle().fill(palette.accent).frame(width: 6, height: 6) }
                    if day.dailyNote != nil {
                        Circle().strokeBorder(palette.muted, lineWidth: 1.5).frame(width: 6, height: 6)
                    }
                }
                .frame(height: 6)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay {
            if isChosen { RoundedRectangle(cornerRadius: 8).strokeBorder(palette.accent, lineWidth: 1.5) }
        }
        .modifier(DayDrop(model: model, date: day.date))
        // Seven columns do not fit larger digits; the large content viewer shows them.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityShowsLargeContentViewer()
        .accessibilityLabel(Text(CalendarText.spoken(day, in: model.calendar)))
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    @ViewBuilder private func chosen(_ day: CalendarDay) -> some View {
        Text(CalendarText.day(day.date, in: model.calendar))
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
        if let note = day.dailyNote {
            Button {
                actions.open(note, nil)
            } label: {
                Label("Open the daily note", icon: .dailyNote)
            }
            .frame(minHeight: 44)
        }
        ForEach(day.entries, id: \.id) { entry in
            CalendarEntryRow(model: model, entry: entry, actions: actions)
        }
        if day.entries.isEmpty {
            Text("No tasks on this day").font(.subheadline).foregroundStyle(palette.muted)
        }
    }
}

// MARK: - The month of the iPad

private struct CalendarMonthGrid: View {
    let model: ViewPanelModel
    let calendar: CalendarModel
    let actions: CalendarActions
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                WeekdayHeader(model: model, days: calendar.days)
                ThinDivider(palette: palette)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(CalendarText.weeks(calendar), id: \.first?.date) { week in
                            HStack(alignment: .top, spacing: 0) {
                                ForEach(week, id: \.date) { day in cell(day) }
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            ThinDivider(.vertical, palette: palette)
            undated
                .frame(width: 240)
        }
    }

    private func cell(_ day: CalendarDay) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 2) {
                DayNumber(model: model, day: day)
                    .accessibilityLabel(Text(CalendarText.spoken(day, in: model.calendar)))
                Spacer(minLength: 0)
                if let note = day.dailyNote {
                    Button {
                        actions.open(note, nil)
                    } label: {
                        AppIconView(.dailyNote).frame(minWidth: 34, minHeight: 34).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.accent)
                    .accessibilityLabel(Text("Open the daily note"))
                }
            }
            ForEach(day.entries, id: \.id) { entry in
                CalendarEntryRow(model: model, entry: entry, actions: actions, isCompact: true)
            }
            Spacer(minLength: 0)
        }
        .padding(4)
        .frame(maxWidth: .infinity, minHeight: 96, maxHeight: .infinity, alignment: .topLeading)
        .background(model.isInShownMonth(day.date) ? Color.clear : palette.chrome)
        .modifier(DayDrop(model: model, date: day.date))
        .overlay(Rectangle().strokeBorder(palette.border, lineWidth: 0.5))
    }

    private var undated: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                Text("No due date")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                ForEach(calendar.undated, id: \.id) { entry in
                    CalendarEntryRow(model: model, entry: entry, actions: actions)
                }
                if calendar.undated.isEmpty {
                    Text("Every open task has a date.").font(.subheadline).foregroundStyle(palette.muted)
                }
            }
            .padding(10)
        }
    }
}

// MARK: - A task

/// A task of the calendar. `isCompact` is the chip of a cell of the month.
private struct CalendarEntryRow: View {
    let model: ViewPanelModel
    let entry: CalendarEntry
    let actions: CalendarActions
    var isCompact = false
    @Environment(\.themePalette) private var palette

    private var look: TaskEntryAppearance { TaskEntryAppearance(state: entry.state, isPreview: entry.isPreview) }

    var body: some View {
        let button = Button {
            actions.open(entry.notePath, entry.line)
        } label: {
            label
        }
        .buttonStyle(.plain)
        // A later occurrence of a recurring task is only a preview and cannot be moved.
        if look.isDraggable {
            button
                .draggable(ViewDragItem(id: entry.id, vault: model.vaultIdentity, snapshot: model.dragSnapshot()))
                .contextMenu {
                    Button {
                        actions.startMove(entry)
                    } label: {
                        Label("Move to Date…", icon: .calendar)
                    }
                }
                .accessibilityActions {
                    Button("Move to Date…") { actions.startMove(entry) }
                }
        } else {
            button
        }
    }

    private var label: some View {
        let shape = RoundedRectangle(cornerRadius: isCompact ? 5 : 8)
        let own = palette.ownSurface(.calendarEntryBG)
        let colors = own ?? palette
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if look.showsRepeatIcon {
                    AppIconView(.recurrence, size: 12)
                        .foregroundStyle(colors.muted)
                        .accessibilityLabel(Text("Upcoming occurrence"))
                }
                if let time = entry.due?.time {
                    Text(verbatim: time.formatted(locale: .current)).monospacedDigit()
                }
                Text(TaskLineMarkdown.attributed(entry.text))
                    .strikethrough(look.isStruckThrough)
                    .lineLimitForTextSize(isCompact ? 2 : 4)
            }
            .font(isCompact ? .caption : .body)
            if !isCompact {
                Text(verbatim: TaskNoteLink(notePath: entry.notePath).text).font(.caption).foregroundStyle(
                    colors.muted
                ).lineLimitForTextSize()
            }
        }
        .foregroundStyle(look.isMuted ? colors.muted : colors.text)
        .frame(maxWidth: .infinity, minHeight: isCompact ? 28 : 44, alignment: .leading)
        .padding(.leading, look.showsStripe ? 8 : 6)
        .padding(.trailing, 6)
        .padding(.vertical, 2)
        .background(own?.background ?? palette.chrome, in: shape)
        .overlay(alignment: .leading) {
            if look.showsStripe { Rectangle().fill(colors.accent).frame(width: 3) }
        }
        .clipShape(shape)
        .overlay {
            if look.hasDashedBorder {
                shape.strokeBorder(colors.muted, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            } else {
                shape.strokeBorder(palette.border)
            }
        }
        .contentShape(shape)
        .accessibilityElement(children: .combine)
    }
}
