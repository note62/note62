import AppIntents
import IconKit
import IconKitUI
import SwiftUI
import VaultKit
import WidgetKit

/// The four quick buttons (docs/10). Open Note62 is no control of its own: a tap on it is a tap on the widget, which
/// opens the app.
enum QuickButton: CaseIterable {
    case newNote, newTask, scan, open

    var icon: AppIcon {
        switch self {
        case .newNote: .newNote
        case .newTask: .tasks
        case .scan: .scanDocument
        case .open: .openWindow
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .newNote: "New Note"
        case .newTask: "New Task"
        case .scan: "New Scan"
        case .open: "Open Note62"
        }
    }

    var link: URL? {
        switch self {
        case .newTask: URL(string: QuickLink.newTask)
        case .scan: URL(string: QuickLink.scan)
        case .newNote, .open: nil
        }
    }
}

/// One button: the icon (and in the small widget its name) on a soft tile of the accent color.
private struct QuickButtonView: View {
    let button: QuickButton
    let colors: WidgetSnapshot.Colors?
    let showsTitle: Bool

    var body: some View {
        if button == .newNote {
            Button(intent: WidgetNewNoteIntent()) { tile }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(button.title))
        } else if let url = button.link {
            Link(destination: url) { tile }
                .accessibilityLabel(Text(button.title))
        } else {
            tile
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(button.title))
        }
    }

    private var tile: some View {
        let accent = colors.flatMap { Color(hex: $0.accent) } ?? .accentColor
        return VStack(spacing: 4) {
            AppIconView(button.icon, size: showsTitle ? 20 : 16)
                .foregroundStyle(accent)
                .widgetAccentable()
            if showsTitle {
                Text(button.title)
                    .font(.caption2)
                    .foregroundStyle(colors.flatMap { Color(hex: $0.text) } ?? .primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
            }
        }
        .padding(2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Translucent, so that the icon stays visible on the tinted home screen.
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(accent.opacity(0.14)))
        .contentShape(Rectangle())
    }
}

/// The row at the top of the widget Today.
struct QuickButtonRow: View {
    let colors: WidgetSnapshot.Colors?

    var body: some View {
        HStack(spacing: 6) {
            ForEach(QuickButton.allCases, id: \.self) {
                QuickButtonView(button: $0, colors: colors, showsTitle: false)
            }
        }
        .frame(height: 30)
    }
}

/// The small widget with the four buttons.
struct QuickButtonsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.quickKind, provider: QuickButtonsProvider()) { entry in
            QuickButtonsView(entry: entry)
        }
        .configurationDisplayName("Quick Buttons")
        .description("New Note, New Task, New Scan and Open Note62.")
        .supportedFamilies([.systemSmall])
    }
}

/// The widget needs no data; the snapshot gives only the colors of the theme.
struct QuickButtonsProvider: TimelineProvider {
    private var entry: TodayEntry {
        guard case .success(let folder) = SharedContainer.url() else { return TodayEntry(date: .now, snapshot: nil) }
        return TodayEntry(date: .now, snapshot: WidgetSnapshot.read(in: folder))
    }

    func placeholder(in context: Context) -> TodayEntry { TodayEntry(date: .now, snapshot: nil) }

    func getSnapshot(in context: Context, completion: @escaping (TodayEntry) -> Void) { completion(entry) }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TodayEntry>) -> Void) {
        completion(Timeline(entries: [entry], policy: .never))
    }
}

struct QuickButtonsView: View {
    let entry: TodayEntry
    @Environment(\.colorScheme) private var scheme

    private var colors: WidgetSnapshot.Colors? {
        scheme == .dark ? entry.snapshot?.dark : entry.snapshot?.light
    }

    var body: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                button(.newNote)
                button(.newTask)
            }
            GridRow {
                button(.scan)
                button(.open)
            }
        }
        .iconLines(of: entry.snapshot)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .containerBackground(for: .widget) {
            colors.flatMap { Color(hex: $0.background) } ?? Color(.systemBackground)
        }
    }

    private func button(_ button: QuickButton) -> some View {
        QuickButtonView(button: button, colors: colors, showsTitle: true)
    }
}

extension Color {
    /// A color of the snapshot, `#RRGGBB`.
    init?(hex: String) {
        guard let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        self.init(
            .sRGB, red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255)
    }
}
