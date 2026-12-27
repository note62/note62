import AppIntents
import WidgetKit

/// The settings of the widget Today.
struct TodayOptions: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Today"
    static let description = IntentDescription("Overdue tasks and the tasks of today.")

    @Parameter(title: "Quick Buttons", default: true)
    var showsQuickButtons: Bool
}

/// ``TodayProvider`` with the settings of the widget.
struct TodayOptionsProvider: AppIntentTimelineProvider {
    private let base = TodayProvider()

    func placeholder(in context: Context) -> TodayEntry { base.placeholder(in: context) }

    func snapshot(for options: TodayOptions, in context: Context) async -> TodayEntry {
        let entry = await withCheckedContinuation { continuation in
            base.getSnapshot(in: context) { continuation.resume(returning: $0) }
        }
        return entry.with(options)
    }

    func timeline(for options: TodayOptions, in context: Context) async -> Timeline<TodayEntry> {
        // Only the entries cross over; the policy of ``TodayProvider`` is always to wait for the app.
        let entries = await withCheckedContinuation { continuation in
            base.getTimeline(in: context) { continuation.resume(returning: $0.entries) }
        }
        return Timeline(entries: entries.map { $0.with(options) }, policy: .never)
    }
}

extension TodayEntry {
    fileprivate func with(_ options: TodayOptions) -> TodayEntry {
        var entry = self
        entry.showsQuickButtons = options.showsQuickButtons
        return entry
    }
}
