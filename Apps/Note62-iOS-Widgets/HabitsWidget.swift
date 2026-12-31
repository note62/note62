import IconKit
import IconKitUI
import SwiftUI
import VaultKit
import WidgetKit

/// The widget Habits (docs/10): the habits planned today with their state and progress; a tap on the box checks
/// today. It reads only the snapshot, like Today.
struct HabitsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.habitsKind, provider: HabitsProvider()) { entry in
            HabitsView(entry: entry)
        }
        .configurationDisplayName("Habits")
        .description("The habits of today; a box checks today.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct HabitsEntry: TimelineEntry, Sendable {
    let date: Date
    let snapshot: WidgetSnapshot?
    /// The paths of the habits checked for the day of ``date`` that the app has not written yet.
    var checked: Set<String> = []
}

struct HabitsProvider: TimelineProvider {
    private var snapshot: WidgetSnapshot? {
        guard case .success(let folder) = SharedContainer.url() else { return nil }
        return WidgetSnapshot.read(in: folder)
    }

    private var checks: [TaskCheck] {
        guard let mailbox = TaskCheckMailbox.shared() else { return [] }
        return mailbox.pending().compactMap { try? mailbox.read($0) }
    }

    private func entry(_ date: Date, _ snapshot: WidgetSnapshot?, _ checks: [TaskCheck]) -> HabitsEntry {
        let day = WidgetSnapshot.day(date, calendar: .current)
        return HabitsEntry(date: date, snapshot: snapshot, checked: snapshot?.waitingHabits(checks, on: day) ?? [])
    }

    func placeholder(in context: Context) -> HabitsEntry { HabitsEntry(date: .now, snapshot: nil) }

    func getSnapshot(in context: Context, completion: @escaping (HabitsEntry) -> Void) {
        completion(entry(.now, snapshot, checks))
    }

    /// The states change at midnight; the app reloads the timeline when a habit changes.
    func getTimeline(in context: Context, completion: @escaping (Timeline<HabitsEntry>) -> Void) {
        let now = Date.now
        let found = snapshot
        let waiting = checks
        let dates = found?.changes(after: now, calendar: .current) ?? [now]
        completion(Timeline(entries: dates.map { entry($0, found, waiting) }, policy: .never))
    }
}

struct HabitsView: View {
    let entry: HabitsEntry
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetFamily) private var family

    private var colors: WidgetSnapshot.Colors? {
        scheme == .dark ? entry.snapshot?.dark : entry.snapshot?.light
    }

    private var limit: Int { family == .systemLarge ? 9 : 3 }

    var body: some View {
        content
            .iconLines(of: entry.snapshot)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .containerBackground(for: .widget) { colors.color(\.background, or: Color(.systemBackground)) }
    }

    @ViewBuilder private var content: some View {
        if let snapshot = entry.snapshot {
            if let rows = snapshot.habitRows(at: entry.date, calendar: .current) {
                list(rows, vault: snapshot.vaultID)
            } else {
                message("Open Note62 to update.")
            }
        } else {
            message("Open Note62 to show your habits.")
        }
    }

    private func list(_ rows: [WidgetSnapshot.HabitRow], vault: UUID) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                AppIconView(.recurrence, size: 14).foregroundStyle(colors.color(\.accent, or: .accentColor))
                Text("Habits").font(.footnote.weight(.semibold))
                    .foregroundStyle(colors.color(\.text, or: .primary))
            }
            if rows.isEmpty { message("No habits today.") }
            ForEach(rows.prefix(limit)) { row in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    box(row, vault: vault)
                    if family != .systemSmall, let url = row.habit.link.flatMap(URL.init(string:)) {
                        Link(destination: url) { line(row) }
                    } else {
                        line(row)
                    }
                }
            }
            Spacer(minLength: 0)
            if rows.count > limit {
                Text("+\(rows.count - limit) more")
                    .font(.caption2)
                    .foregroundStyle(colors.color(\.muted, or: .secondary))
            }
        }
    }

    private func line(_ row: WidgetSnapshot.HabitRow) -> some View {
        let waits = entry.checked.contains(row.id)
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: row.habit.name)
                .font(.caption)
                .lineLimit(1)
                .foregroundStyle(colors.color(\.text, or: .primary))
                .privacySensitive()
            Spacer(minLength: 0)
            if waits {
                // Not in the note yet: the app writes it (on iOS 26 when it is opened next).
                AppIconView(.history, size: 10).foregroundStyle(colors.color(\.muted, or: .secondary))
                    .accessibilityHidden(true)
            } else if family != .systemSmall {
                // The progress is the one of before the check while it waits, so it is not shown then.
                Text(verbatim: row.day.detail)
                    .font(.caption2.monospacedDigit())
                    .lineLimit(1)
                    .foregroundStyle(colors.color(\.muted, or: .secondary))
                    .privacySensitive()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(state(row))
    }

    private func state(_ row: WidgetSnapshot.HabitRow) -> Text {
        entry.checked.contains(row.id) ? Text("Done, not yet saved") : Text(verbatim: row.day.state)
    }

    /// Checking goes one way only, as for a task: a checked box does nothing.
    @ViewBuilder private func box(_ row: WidgetSnapshot.HabitRow, vault: UUID) -> some View {
        let waits = entry.checked.contains(row.id)
        if !waits, !row.day.isChecked {
            Button(intent: CheckHabitIntent(habit: row.habit.path, note: row.habit.note, vault: vault)) {
                mark(row.day.mark).padding(6).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(-6)
            .accessibilityLabel(Text("Check \(row.habit.name)"))
            .accessibilityValue(state(row))
            .privacySensitive()
        } else {
            mark(waits ? .doneToday : row.day.mark)
                .accessibilityElement()
                .accessibilityLabel(Text(verbatim: row.habit.name))
                .accessibilityValue(state(row))
                .privacySensitive()
        }
    }

    /// The square of a habit with the marks of the app (`HabitMarkBox`): every state has a sign, not only a color.
    private func mark(_ mark: WidgetSnapshot.Habit.Mark) -> some View {
        let square = RoundedRectangle(cornerRadius: 3, style: .continuous)
        let success = colors.color(\.success, or: .green)
        let background = colors.color(\.background, or: Color(.systemBackground))
        return ZStack {
            switch mark {
            case .done:
                square.fill(success)
                AppIconView(.check, size: 9).foregroundStyle(background)
            case .doneToday:
                square.strokeBorder(success, lineWidth: 1)
                AppIconView(.check, size: 9).foregroundStyle(success)
            case .open:
                square.strokeBorder(colors.color(\.faint, or: .secondary), lineWidth: 1)
            case .urgent:
                square.fill(colors.color(\.warning, or: .yellow))
                Text(verbatim: "!").font(.system(size: 9, weight: .heavy)).foregroundStyle(background)
            case .missed:
                square.fill(colors.color(\.overdue, or: .red))
                AppIconView(.close, size: 9).foregroundStyle(background)
            }
        }
        .frame(width: 12, height: 12)
    }

    private func message(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption).foregroundStyle(colors.color(\.muted, or: .secondary))
    }
}
