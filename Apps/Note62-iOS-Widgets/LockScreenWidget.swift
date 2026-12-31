import IconKit
import IconKitUI
import SwiftUI
import VaultKit
import WidgetKit

/// The widget of the lock screen (docs/10): the number of tasks for today and the next one. It reads the snapshot of
/// the widget Today. The system draws it in one color, so it takes only the lines of the icons from the theme; the text
/// of a task is privacy sensitive and leaves the screen when the person hides such content.
struct LockScreenWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.lockScreenKind, provider: TodayProvider()) { entry in
            LockScreenView(entry: entry)
        }
        .configurationDisplayName("Tasks Today")
        .description("The number of tasks for today and the next one.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct LockScreenView: View {
    let entry: TodayEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let shown = entry.snapshot?.lockScreen(at: entry.date, calendar: .current, checked: entry.checked)
        content(shown)
            .iconLines(of: entry.snapshot)
            .containerBackground(for: .widget) { Color.clear }
            // A tap on the next task opens its note; without a link the tap opens the app.
            .widgetURL(shown?.next?.item.link.flatMap(URL.init(string:)))
    }

    @ViewBuilder private func content(_ shown: WidgetLockScreen?) -> some View {
        switch family {
        case .accessoryCircular:
            circle(shown)
        case .accessoryInline:
            // One line of text: only the count, so that nothing of it has to be hidden.
            if let shown {
                Text("Tasks today: \(shown.total)")
            } else {
                Text("Open Note62")
            }
        default:
            rectangle(shown)
        }
    }

    private func circle(_ shown: WidgetLockScreen?) -> some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 1) {
                AppIconView(.tasks, size: 16)
                if let shown {
                    Text(shown.total, format: .number).font(.title3.weight(.semibold)).minimumScaleFactor(0.6)
                } else {
                    Text(verbatim: "–").font(.title3)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shown.map { Text("Tasks today: \($0.total)") } ?? Text("Open Note62"))
    }

    private func rectangle(_ shown: WidgetLockScreen?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                AppIconView(.tasks, size: 12)
                if let shown {
                    Text("Tasks today: \(shown.total)")
                } else {
                    Text("Today")
                }
            }
            .font(.caption.weight(.semibold))
            .widgetAccentable()
            if let row = shown?.next {
                Text(verbatim: row.item.text)
                    .font(.caption)
                    .lineLimit(row.item.time == nil ? 2 : 1)
                    .privacySensitive()
                if let time = row.item.time {
                    Text(verbatim: time).font(.caption2.monospacedDigit()).privacySensitive()
                }
            } else if let shown {
                if shown.total == 0 { Text("Nothing due today.").font(.caption) }
            } else {
                Text("Open Note62 to show your tasks.").font(.caption2).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
