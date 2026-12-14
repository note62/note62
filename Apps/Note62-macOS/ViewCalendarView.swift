import SharedUI
import SwiftUI
import TasksKit
import ViewsKit

/// The calendar of tasks (docs/18): a month in whole weeks and the tasks without a date. A task dropped on a day
/// gets that day as its `@date`.
struct ViewCalendarView: View {
    @Environment(\.chrome) private var chrome
    let session: VaultSession
    let model: ViewPanelModel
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
                Hairline()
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
            Hairline(vertical: true)
            UndatedList(session: session, model: model, entries: calendar.undated)
        }
        .background(chrome.background)
    }

    private var navigation: some View {
        HStack(spacing: 8) {
            Text(ViewText.date(model.month, style: .dateTime.month(.wide).year()))
                .chromeFont(16, .semibold)
            Spacer(minLength: 0)
            Button {
                Task { await model.showMonth(offset: -1) }
            } label: {
                Image(systemName: "chevron.left")
            }
            .help("Previous Month")
            .accessibilityLabel(Text("Previous Month"))
            Button("Today") { Task { await model.showCurrentMonth() } }
            Button {
                Task { await model.showMonth(offset: 1) }
            } label: {
                Image(systemName: "chevron.right")
            }
            .help("Next Month")
            .accessibilityLabel(Text("Next Month"))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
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
                    .foregroundStyle(day.isToday ? Color.white : (inMonth ? .primary : .secondary))
                    .frame(minWidth: 20, minHeight: 20)
                    .background(day.isToday ? chrome.accent : .clear, in: Circle())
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
        let finished = entry.state == .done || entry.state == .cancelled
        let chip = HStack(spacing: 4) {
            if let time = entry.due?.time {
                Text(time.formatted(locale: model.locale)).chromeFont(10).monospacedDigit()
            }
            Text(entry.text).lineLimit(1).strikethrough(finished)
        }
        .chromeFont(11)
        .foregroundStyle(entry.isPreview || finished ? Color.secondary : chrome.accent)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (entry.isPreview || finished ? Color.primary : chrome.accent).opacity(0.1),
            in: RoundedRectangle(cornerRadius: 5)
        )
        .onTapGesture { session.open(entry.notePath, line: entry.line) }
        .help(entry.text)
        if entry.isPreview {
            chip
        } else {
            chip.draggable(ViewDragItem(id: entry.id, vault: model.vaultIdentity, snapshot: model.dragSnapshot()))
        }
    }
}

/// Open tasks that have no date: dragged to a day they get one.
private struct UndatedList: View {
    @Environment(\.chrome) private var chrome
    let session: VaultSession
    let model: ViewPanelModel
    let entries: [CalendarEntry]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No due date")
                .chromeFont(11, .semibold)
                .textCase(.uppercase)
                .tracking(0.66)
                .foregroundStyle(chrome.muted)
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
        .frame(width: 220)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}
