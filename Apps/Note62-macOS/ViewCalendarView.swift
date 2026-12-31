import EditorKit
import SharedUI
import SwiftUI
import TasksKit
import ThemeKit
import ViewsKit

/// The calendar of tasks (docs/18): a month in whole weeks and the tasks without a date. A task dropped on a day
/// gets that day as its `@date`.
struct ViewCalendarView: View {
    @Environment(\.chrome) private var chrome
    let session: VaultSession
    @Bindable var model: ViewPanelModel
    let calendar: CalendarModel

    private var weeks: [[CalendarDay]] {
        stride(from: 0, to: calendar.days.count, by: 7).map {
            Array(calendar.days[$0..<min($0 + 7, calendar.days.count)])
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                navigation
                weekdayHeader
                ThinDivider(palette: chrome)
                VStack(spacing: 0) {
                    ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                        HStack(spacing: 0) {
                            ForEach(week, id: \.date) { day in
                                DayCell(
                                    session: session, model: model, day: day,
                                    inMonth: day.date.month == model.month.month)
                            }
                        }
                    }
                }
            }
            UndatedColumnView(session: session, model: model, entries: calendar.undated)
        }
        .background(chrome.background)
    }

    /// One row, or the month above its controls when a narrow panel or a language with long words needs it: the
    /// texts do not break into lines.
    private var navigation: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                monthName
                Spacer(minLength: 0)
                monthControls
            }
            VStack(alignment: .leading, spacing: 6) {
                monthName
                monthControls
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var monthName: some View {
        Text(ViewText.date(model.month, style: .dateTime.month(.wide).year()))
            .chromeFont(16, .semibold)
            .lineLimit(1)
    }

    private var monthControls: some View {
        HStack(spacing: 8) {
            Toggle("Show Done", isOn: $model.showsFinishedTasks)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .chromeFont(12)
                .lineLimit(1)
                .help("Show done and cancelled tasks in the calendar")
            AppIconButton(.chevronLeft, label: "Previous Month") { Task { await model.showMonth(offset: -1) } }
            Button("Today") { Task { await model.showCurrentMonth() } }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            AppIconButton(.chevronRight, label: "Next Month") { Task { await model.showMonth(offset: 1) } }
        }
    }

    private var weekdayHeader: some View {
        HStack(spacing: 0) {
            ForEach(Array(calendar.days.prefix(7).enumerated()), id: \.offset) { _, day in
                Text(ViewText.date(day.date, style: .dateTime.weekday(.abbreviated)))
                    .chromeFont(11, .semibold)
                    .textCase(.uppercase)
                    .tracking(0.66)
                    .foregroundStyle(chrome.muted)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.bottom, 6)
    }
}

private struct DayCell: View {
    @Environment(\.chrome) private var chrome
    let session: VaultSession
    let model: ViewPanelModel
    let day: CalendarDay
    let inMonth: Bool

    @State private var isTargeted = false
    @State private var showsAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text("\(day.date.day)")
                    .chromeFont(11, day.isToday ? .bold : .medium)
                    .foregroundStyle(day.isToday ? chrome.calendarToday.label : (inMonth ? .primary : .secondary))
                    .frame(minWidth: 20, minHeight: 20)
                    .background(day.isToday ? chrome.calendarToday.fill : .clear, in: Circle())
                if let note = day.dailyNote {
                    Button {
                        session.open(note)
                    } label: {
                        Circle().fill(chrome.accent).frame(width: 6, height: 6).padding(4)
                    }
                    .buttonStyle(.plain)
                    .help("Open the daily note")
                    .accessibilityLabel(Text("Open the daily note"))
                }
                Spacer(minLength: 0)
            }
            ForEach(day.entries.prefix(4), id: \.id) { entry in
                EntryChip(session: session, model: model, entry: entry)
            }
            if day.entries.count > 4 {
                Button {
                    showsAll = true
                } label: {
                    Text("+\(day.entries.count - 4)").chromeFont(10).foregroundStyle(chrome.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show all tasks of the day")
                .accessibilityLabel(Text("Show all \(day.entries.count) tasks of the day"))
                .popover(isPresented: $showsAll, arrowEdge: .bottom) {
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(day.entries, id: \.id) { entry in
                                EntryChip(session: session, model: model, entry: entry)
                            }
                        }
                        .padding(10)
                    }
                    .frame(width: 260)
                    .frame(maxHeight: 320)
                    .solidPopover()
                }
            }
            Spacer(minLength: 0)
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(isTargeted ? chrome.accent.opacity(0.14) : (inMonth ? .clear : chrome.chrome.opacity(0.6)))
        .overlay(Rectangle().strokeBorder(chrome.border, lineWidth: 0.5))
        .dropDestination(for: ViewDragItem.self) { items, _ in
            guard let item = items.first else { return false }
            Task { await model.moveEntry(item.id, fromVault: item.vault, snapshot: item.snapshot, toDay: day.date) }
            return true
        } isTargeted: {
            isTargeted = $0
        }
    }
}

private struct EntryChip: View {
    @Environment(\.chrome) private var chrome
    let session: VaultSession
    let model: ViewPanelModel
    let entry: CalendarEntry

    var body: some View {
        let look = TaskEntryAppearance(state: entry.state, isPreview: entry.isPreview)
        let shape = RoundedRectangle(cornerRadius: 5)
        let own = chrome.ownSurface(.calendarEntryBG)
        let colors = own ?? chrome
        let chip = HStack(spacing: 4) {
            if look.showsRepeatIcon {
                AppIconView(.recurrence, size: 10).foregroundStyle(colors.muted)
            }
            if let time = entry.due?.time {
                Text(time.formatted(locale: model.locale)).chromeFont(10).monospacedDigit()
            }
            TaskLineText(text: entry.text, look: look).lineLimit(1)
        }
        .chromeFont(11)
        .foregroundStyle(look.isMuted ? colors.muted : own?.text ?? Color.primary)
        .padding(.leading, look.showsStripe ? 8 : 6)
        .padding(.trailing, 6)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(own?.background ?? Color.primary.opacity(0.06), in: shape)
        .overlay(alignment: .leading) {
            if look.showsStripe { Rectangle().fill(colors.accent).frame(width: 3) }
        }
        .clipShape(shape)
        .overlay {
            if look.hasDashedBorder {
                shape.strokeBorder(colors.muted, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            }
        }
        let button = Button {
            session.open(entry.notePath, line: .disk(DiskLine(entry.line)))
        } label: {
            chip
        }
        .buttonStyle(.plain)
        .help(TaskLineMarkdown.plain(entry.text))
        if look.isDraggable {
            button.draggable(ViewDragItem(id: entry.id, vault: model.vaultIdentity, snapshot: model.dragSnapshot()))
        } else {
            button
        }
    }
}

/// The text of a task as it looks in a note (docs/18): in the normal colour, struck through when finished.
struct TaskLineText: View {
    let text: String
    let look: TaskEntryAppearance

    var body: some View {
        Text(TaskLineMarkdown.attributed(text)).strikethrough(look.isStruckThrough)
    }
}

/// The column of open tasks that have no date: dragged to a day they get one. Its left edge is dragged to change
/// the width, a button collapses it; both are kept.
private struct UndatedColumnView: View {
    @Environment(\.chrome) private var chrome
    let session: VaultSession
    let model: ViewPanelModel
    let entries: [CalendarEntry]

    @AppStorage(UndatedColumn.widthKey) private var storedWidth = UndatedColumn.defaultWidth
    @AppStorage(UndatedColumn.collapsedKey) private var collapsed = false
    @State private var dragStart: Double?

    private var width: Double { UndatedColumn.clamped(storedWidth) }

    var body: some View {
        HStack(spacing: 0) {
            ThinDivider(.vertical, palette: chrome)
            if collapsed {
                AppIconButton(.chevronLeft, label: "Show the tasks without a due date") { collapsed = false }
                    .padding(.horizontal, 4)
                    .padding(.top, 8)
                    .frame(maxHeight: .infinity, alignment: .top)
            } else {
                resizeHandle
                UndatedList(session: session, model: model, entries: entries) { collapsed = true }
                    .frame(width: width)
            }
        }
    }

    /// The edge between the grid and the column: dragged left the column grows.
    private var resizeHandle: some View {
        Color.clear
            .frame(width: 6)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStart ?? width
                        dragStart = start
                        storedWidth = UndatedColumn.clamped(start - value.translation.width)
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .accessibilityLabel(Text("Resize the column of tasks without a due date"))
    }
}

private struct UndatedList: View {
    @Environment(\.chrome) private var chrome
    let session: VaultSession
    let model: ViewPanelModel
    let entries: [CalendarEntry]
    let collapse: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text("No due date")
                    .chromeFont(11, .semibold)
                    .textCase(.uppercase)
                    .tracking(0.66)
                    .foregroundStyle(chrome.muted)
                    .lineLimit(1)
                Spacer(minLength: 0)
                AppIconButton(.chevronRight, label: "Hide the tasks without a due date", action: collapse)
            }
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(entries, id: \.id) { entry in
                        EntryChip(session: session, model: model, entry: entry)
                    }
                }
            }
            if entries.isEmpty {
                Text("Every open task has a date.").chromeFont(12).foregroundStyle(chrome.muted)
            }
        }
        .padding(12)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}
