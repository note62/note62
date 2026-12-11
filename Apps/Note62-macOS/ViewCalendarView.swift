import SharedUI
import SwiftUI
import TasksKit
import ViewsKit

/// The calendar of tasks (docs/18): a month in whole weeks and the tasks without a date. A task dropped on a day
/// gets that day as its `@date`.
struct ViewCalendarView: View {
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
                Divider()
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
            Divider()
            UndatedList(session: session, entries: calendar.undated)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var navigation: some View {
        HStack(spacing: 8) {
            Text(ViewText.date(model.month, style: .dateTime.month(.wide).year()))
                .font(.title3.weight(.semibold))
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
                    .font(.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.bottom, 6)
    }
}

private struct DayCell: View {
    let session: VaultSession
    let model: ViewPanelModel
    let day: CalendarDay
    let inMonth: Bool

    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text("\(day.date.day)")
                    .font(.caption.weight(day.isToday ? .bold : .medium))
                    .foregroundStyle(day.isToday ? Color.white : (inMonth ? .primary : .secondary))
                    .frame(minWidth: 20, minHeight: 20)
                    .background(day.isToday ? Color.accentColor : .clear, in: Circle())
                if let note = day.dailyNote {
                    Button {
                        session.open(note)
                    } label: {
                        Circle().fill(Color.accentColor).frame(width: 6, height: 6).padding(4)
                    }
                    .buttonStyle(.plain)
                    .help("Open the daily note")
                    .accessibilityLabel(Text("Open the daily note"))
                }
                Spacer(minLength: 0)
            }
            ForEach(day.entries.prefix(4), id: \.id) { entry in
                EntryChip(session: session, entry: entry)
            }
            if day.entries.count > 4 {
                Text("+\(day.entries.count - 4)").font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(isTargeted ? Color.accentColor.opacity(0.14) : (inMonth ? .clear : Color.primary.opacity(0.03)))
        .overlay(Rectangle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        .dropDestination(for: ViewDragItem.self) { items, _ in
            guard let item = items.first else { return false }
            Task { await model.moveEntry(item.id, toDay: day.date) }
            return true
        } isTargeted: {
            isTargeted = $0
        }
    }
}

private struct EntryChip: View {
    let session: VaultSession
    let entry: CalendarEntry

    var body: some View {
        let finished = entry.state == .done || entry.state == .cancelled
        let chip = HStack(spacing: 4) {
            if let time = entry.due?.time { Text(time.description).font(.caption2.monospacedDigit()) }
            Text(entry.text).lineLimit(1).strikethrough(finished)
        }
        .font(.caption)
        .foregroundStyle(entry.isPreview || finished ? Color.secondary : Color.accentColor)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (entry.isPreview || finished ? Color.primary : Color.accentColor).opacity(0.1),
            in: RoundedRectangle(cornerRadius: 5)
        )
        .onTapGesture { session.open(entry.notePath, line: entry.line) }
        .help(entry.text)
        if entry.isPreview {
            chip
        } else {
            chip.draggable(ViewDragItem(id: entry.id))
        }
    }
}

/// Open tasks that have no date: dragged to a day they get one.
private struct UndatedList: View {
    let session: VaultSession
    let entries: [CalendarEntry]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No due date")
                .font(.caption.weight(.semibold))
                .textCase(.uppercase)
                .tracking(0.6)
                .foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(entries, id: \.id) { entry in
                        EntryChip(session: session, entry: entry)
                    }
                }
            }
            if entries.isEmpty {
                Text("Every open task has a date.").font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(width: 220)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}
