import IconKit
import IconKitUI
import SwiftUI
import VaultKit
import WidgetKit

@main
struct Note62Widgets: WidgetBundle {
    var body: some Widget {
        TodayWidget()
        HabitsWidget()
        LockScreenWidget()
        QuickButtonsWidget()
        NewNoteControl()
        NewTaskControl()
    }
}

/// The widget Today (docs/10): overdue tasks and the tasks of today. It reads only the snapshot the app wrote into
/// the shared container and draws it; a tap on a task opens its note in the app, a tap on its box checks it.
struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: WidgetSnapshot.todayKind, intent: TodayOptions.self, provider: TodayOptionsProvider()
        ) { entry in
            TodayView(entry: entry)
        }
        .configurationDisplayName("Today")
        .description("Overdue tasks and the tasks of today.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct TodayEntry: TimelineEntry, Sendable {
    let date: Date
    /// nil: the app has written nothing (no App Group, no vault open yet).
    let snapshot: WidgetSnapshot?
    /// The tasks checked in the widget that the app has not written yet.
    var checked: Set<String> = []
    var showsQuickButtons = true
}

struct TodayProvider: TimelineProvider {
    private var snapshot: WidgetSnapshot? {
        guard case .success(let folder) = SharedContainer.url() else { return nil }
        return WidgetSnapshot.read(in: folder)
    }

    private func checked(in snapshot: WidgetSnapshot?) -> Set<String> {
        guard let snapshot, let mailbox = TaskCheckMailbox.shared() else { return [] }
        return snapshot.waiting(mailbox.pending().compactMap { try? mailbox.read($0) })
    }

    func placeholder(in context: Context) -> TodayEntry { TodayEntry(date: .now, snapshot: nil) }

    func getSnapshot(in context: Context, completion: @escaping (TodayEntry) -> Void) {
        let found = snapshot
        completion(TodayEntry(date: .now, snapshot: found, checked: checked(in: found)))
    }

    /// One entry for now, for each due time still ahead and for each following midnight. The app reloads the
    /// timeline when the tasks change.
    func getTimeline(in context: Context, completion: @escaping (Timeline<TodayEntry>) -> Void) {
        let now = Date.now
        let found = snapshot
        let dates = found?.changes(after: now, calendar: .current) ?? [now]
        let checked = checked(in: found)
        completion(
            Timeline(entries: dates.map { TodayEntry(date: $0, snapshot: found, checked: checked) }, policy: .never))
    }
}

struct TodayView: View {
    let entry: TodayEntry
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var colors: WidgetSnapshot.Colors? {
        scheme == .dark ? entry.snapshot?.dark : entry.snapshot?.light
    }

    /// The row of the quick buttons takes the room of a task or two.
    private var limit: Int {
        let rows = family == .systemLarge ? 9 : 3
        return entry.showsQuickButtons ? rows - (family == .systemLarge ? 2 : 1) : rows
    }

    var body: some View {
        VStack(spacing: 8) {
            if entry.showsQuickButtons { QuickButtonRow(colors: colors) }
            content
        }
        .iconLines(of: entry.snapshot)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .containerBackground(for: .widget) { color(\.background, or: Color(.systemBackground)) }
    }

    @ViewBuilder private var content: some View {
        if let snapshot = entry.snapshot {
            let today = snapshot.today(at: entry.date, calendar: .current)
            if today.isOutdated {
                message("Open Note62 to update.")
            } else {
                list(today)
            }
        } else {
            message("Open Note62 to show your tasks.")
        }
    }

    private func list(_ today: WidgetToday) -> some View {
        let shown = Array(today.rows.prefix(limit))
        return VStack(alignment: .leading, spacing: 6) {
            // A checked task no longer counts, although its row stays until the app has written it.
            header(count: today.count(without: entry.checked))
            if today.total == 0 {
                message("Nothing due today.")
            }
            ForEach(shown) { row in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    box(row)
                    // The small widget has one tap target besides the boxes (the app); links work in the larger ones.
                    if family != .systemSmall, let url = row.item.link.flatMap(URL.init(string:)) {
                        Link(destination: url) { line(row) }
                    } else {
                        line(row)
                    }
                }
            }
            Spacer(minLength: 0)
            if today.total > shown.count, today.total > 0 {
                Text("+\(today.total - shown.count) more")
                    .font(.caption2)
                    .foregroundStyle(color(\.muted, or: .secondary))
            }
        }
    }

    private func header(count: Int) -> some View {
        HStack(spacing: 6) {
            AppIconView(.tasks, size: 14).foregroundStyle(color(\.accent, or: .accentColor))
            Text("Today").font(.footnote.weight(.semibold)).foregroundStyle(color(\.text, or: .primary))
            Spacer(minLength: 4)
            Text(count, format: .number)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(color(\.muted, or: .secondary))
        }
    }

    private func line(_ row: WidgetToday.Row) -> some View {
        let checked = entry.checked.contains(row.id)
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let priority = row.item.priority {
                Text(verbatim: priority).font(.caption.weight(.bold)).foregroundStyle(color(\.priority, or: .orange))
            }
            Text(verbatim: row.item.text)
                .font(.caption)
                .lineLimit(family == .systemLarge ? 2 : 1)
                .strikethrough(checked)
                .foregroundStyle(
                    checked
                        ? color(\.muted, or: .secondary)
                        : row.isOverdue ? color(\.overdue, or: .red) : color(\.text, or: .primary)
                )
                .privacySensitive()
            Spacer(minLength: 0)
            if checked {
                // Not in the note yet: the app writes it (on iOS 26 when it is opened next).
                AppIconView(.history, size: 10).foregroundStyle(color(\.muted, or: .secondary))
                    .accessibilityHidden(true)
            }
            if let time = row.item.time { timeLabel(time, isOverdue: row.isOverdue) }
        }
        // The colors say it to the eye only.
        .accessibilityElement(children: .combine)
        .accessibilityValue(state(row))
    }

    /// The time of a task. An overdue one lies on the pair of a theme that sets it, only in full color: a tinted
    /// widget has one color, which would hide the time on its fill.
    @ViewBuilder private func timeLabel(_ time: String, isOverdue: Bool) -> some View {
        let text = Text(verbatim: time).font(.caption2.monospacedDigit())
        let chip = isOverdue && renderingMode == .fullColor ? colors?.overdueChip : nil
        if let chip, let fill = Color(hex: chip.fill), let label = Color(hex: chip.label) {
            text.foregroundStyle(label)
                .padding(.horizontal, 4)
                .background(fill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        } else {
            text.foregroundStyle(isOverdue ? color(\.overdue, or: .red) : color(\.muted, or: .secondary))
        }
    }

    private func state(_ row: WidgetToday.Row) -> Text {
        if entry.checked.contains(row.id) { return Text("Done, not yet saved") }
        return switch (row.item.isInProgress, row.isOverdue) {
        case (true, true): Text("In progress, overdue")
        case (true, false): Text("In progress")
        case (false, true): Text("Overdue")
        case (false, false): Text("task.state.open")
        }
    }

    /// The box of a task. Checking goes one way only: a checked box does nothing.
    @ViewBuilder private func box(_ row: WidgetToday.Row) -> some View {
        let checked = entry.checked.contains(row.id)
        if let vault = entry.snapshot?.vaultID, !checked, !row.item.source.isEmpty {
            Button(intent: CheckTaskIntent(task: row.id, vault: vault, source: row.item.source)) {
                // A finger needs more than the drawn square.
                mark(row, checked: false).padding(6).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(-6)
            .accessibilityLabel(Text("Check \(row.item.text)"))
            .privacySensitive()
        } else {
            mark(row, checked: checked)
                .accessibilityElement()
                .accessibilityLabel(Text(verbatim: row.item.text))
                .accessibilityValue(state(row))
                .privacySensitive()
        }
    }

    private func mark(_ row: WidgetToday.Row, checked: Bool) -> some View {
        let square = RoundedRectangle(cornerRadius: 3, style: .continuous)
        let tint =
            row.item.isInProgress || checked ? color(\.accent, or: .accentColor) : color(\.faint, or: .secondary)
        return ZStack {
            square.strokeBorder(tint, lineWidth: 1)
            if checked {
                AppIconView(.check, size: 9).foregroundStyle(tint)
            } else if row.item.isInProgress {
                square.fill(tint).mask(alignment: .leading) { Rectangle().frame(width: 6) }
            }
        }
        .frame(width: 12, height: 12)
    }

    private func message(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption).foregroundStyle(color(\.muted, or: .secondary))
    }

    private func color(_ part: KeyPath<WidgetSnapshot.Colors, String>, or fallback: Color) -> Color {
        colors.color(part, or: fallback)
    }
}

extension View {
    /// The icons of a widget have the lines of the theme of the app.
    func iconLines(of snapshot: WidgetSnapshot?) -> some View { modifier(WidgetIconLines(snapshot: snapshot)) }
}

private struct WidgetIconLines: ViewModifier {
    let snapshot: WidgetSnapshot?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let name = scheme == .dark ? snapshot?.dark.iconLines : snapshot?.light.iconLines
        let lines = name.flatMap(IconLines.init(rawValue:)) ?? .standard
        content.environment(\.iconLines, lines.legible(increasedContrast: contrast == .increased))
    }
}

extension WidgetSnapshot.Colors? {
    /// The color of the theme of the app, or `fallback` without a snapshot (or without that color in it).
    func color(_ part: KeyPath<WidgetSnapshot.Colors, String>, or fallback: Color) -> Color {
        hex(self?[keyPath: part], or: fallback)
    }

    func color(_ part: KeyPath<WidgetSnapshot.Colors, String?>, or fallback: Color) -> Color {
        hex(self?[keyPath: part], or: fallback)
    }

    private func hex(_ hex: String?, or fallback: Color) -> Color {
        guard let hex, let value = UInt32(hex.dropFirst(), radix: 16) else { return fallback }
        return Color(
            .sRGB, red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255)
    }
}
