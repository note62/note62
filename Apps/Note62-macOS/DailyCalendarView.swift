import SharedUI
import SwiftUI
import ThemeKit

/// The calendar of the daily notes above the tree of the files (docs/09): a month with a dot under the days that
/// have a note, today marked, the day of the open daily note selected. A click on a day opens its note, or creates
/// it (the same command as ⌘D and ⌥⌘←/→). Collapsible, the state is remembered. The vault that does not use daily
/// notes does not show it.
struct DailyCalendarBlock: View {
    let session: VaultSession
    @Environment(\.chrome) private var chrome
    @Environment(\.locale) private var locale
    @AppStorage("dailyCalendarExpanded") private var expanded = true
    @State private var anchor = Date()

    var body: some View {
        if session.dailyNotesEnabled {
            VStack(spacing: 0) {
                header
                if expanded {
                    let calendar = VaultSession.dailyCalendar(
                        firstWeekday: Calendar.current.firstWeekday, locale: locale)
                    let month = session.dailyNoteMonth(containing: anchor, calendar: calendar, today: Date())
                    DailyCalendarMonthView(
                        month: month, calendar: calendar, previous: { move(-1, calendar) }, next: { move(1, calendar) },
                        today: {
                            anchor = Date()
                            Task { await session.openDailyNote(for: Date()) }
                        },
                        open: { day in Task { await session.openDailyNote(for: day.date) } })
                }
            }
            .padding(.bottom, expanded ? 8 : 0)
            .overlay(alignment: .bottom) { chrome.hairline.frame(height: 1) }
            // The month follows the open daily note (a shortcut, a link or the tree can open another day).
            .onChange(of: session.openDailyNoteDate) { _, date in
                if let date { anchor = date }
            }
            .onAppear {
                if let date = session.openDailyNoteDate { anchor = date }
            }
        }
    }

    private func move(_ months: Int, _ calendar: Calendar) {
        anchor = DailyNoteMonth.month(months, from: anchor, calendar: calendar)
    }

    private var header: some View {
        Button {
            expanded.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 12)
                Text("Calendar").chromeFont(12, .semibold)
                Spacer(minLength: 0)
            }
            .foregroundStyle(chrome.muted)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Calendar"))
        .accessibilityValue(Text(expanded ? "Expanded" : "Collapsed"))
        .accessibilityAddTraits(.isHeader)
    }
}

/// The month itself: the title with the buttons, the names of the weekdays and the six weeks.
private struct DailyCalendarMonthView: View {
    let month: DailyNoteMonth
    let calendar: Calendar
    let previous: () -> Void
    let next: () -> Void
    let today: () -> Void
    let open: (DailyNoteMonth.Day) -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 2) {
                Text(month.title)
                    .chromeFont(12, .semibold)
                    .foregroundStyle(chrome.text)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button(action: previous) { Image(systemName: "chevron.left") }
                    .buttonStyle(AppButtonStyle(.text, palette: chrome))
                    .help("Previous Month")
                    .accessibilityLabel(Text("Previous Month"))
                Button("Today", action: today)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .help("Open today's daily note")
                Button(action: next) { Image(systemName: "chevron.right") }
                    .buttonStyle(AppButtonStyle(.text, palette: chrome))
                    .help("Next Month")
                    .accessibilityLabel(Text("Next Month"))
            }
            .padding(.horizontal, 8)
            HStack(spacing: 0) {
                ForEach(Array(month.weekdaySymbols.enumerated()), id: \.offset) { index, symbol in
                    Text(symbol)
                        .chromeFont(10, .semibold)
                        .foregroundStyle(chrome.muted)
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                        .help(month.weekdayNames[index])
                }
            }
            .padding(.horizontal, 8)
            ForEach(Array(month.weeks.enumerated()), id: \.offset) { _, week in
                HStack(spacing: 0) {
                    ForEach(week) { day in
                        DailyCalendarDay(day: day, calendar: calendar) { open(day) }
                    }
                }
                .padding(.horizontal, 8)
            }
        }
    }
}

/// A day of the grid: a button, the number with a dot under it when the day has a note. Today is a filled circle,
/// the day of the open daily note a soft accent tile.
private struct DailyCalendarDay: View {
    let day: DailyNoteMonth.Day
    let calendar: Calendar
    let action: () -> Void
    @Environment(\.chrome) private var chrome
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Text("\(day.number)")
                    .chromeFont(11, day.isToday ? .bold : .regular)
                    .foregroundStyle(numberColor)
                    .frame(width: 20, height: 20)
                    .background(day.isToday ? chrome.accent : .clear, in: Circle())
                Circle()
                    .fill(day.hasNote ? chrome.accent : .clear)
                    .frame(width: 4, height: 4)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(background)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(day.hasNote ? "Open the daily note" : "Create the daily note")
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(day.isToday ? "Today" : ""))
        .accessibilityAddTraits(day.isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var label: LocalizedStringKey {
        let name = DailyNoteMonth.longName(of: day.date, calendar: calendar)
        return day.hasNote ? "\(name), daily note" : "\(name), no daily note yet"
    }

    private var numberColor: Color {
        if day.isToday { return .white }
        if day.isSelected { return chrome.accentText }
        return day.isInMonth ? chrome.text : chrome.muted.opacity(0.6)
    }

    private var background: Color {
        if day.isSelected { return chrome.accentSoft }
        return hovering ? chrome.hover : .clear
    }
}
