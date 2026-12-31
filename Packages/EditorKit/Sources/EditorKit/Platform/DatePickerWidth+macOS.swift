#if canImport(AppKit)
import AppKit
import ThemeKit

/// The width of the date picker: the seven columns of the calendar, or more when a row of texts needs it (#1624), so
/// that no button is cut in any language. It depends on the language only, not on what the picker shows.
enum DatePickerWidth {
    static let least: CGFloat = 248
    /// A text that would need more is cut, the popover has to fit into a small window.
    static let most: CGFloat = 340
    static let margin: CGFloat = 12

    /// `text` gives the text of a key in the language of the picker.
    static func width(labelColumn: CGFloat, text: (String) -> String) -> CGFloat {
        let widest = rows(labelColumn: labelColumn, text: text).max() ?? 0
        return min(max(least, widest + 2 * margin), most)
    }

    /// What each row of the picker needs, without the margins.
    private static func rows(labelColumn: CGFloat, text: (String) -> String) -> [CGFloat] {
        func button(_ key: String) -> CGFloat { width(of: text(key), size: 12, .medium) + 20 }
        // Segments are equally wide and the selected one is semibold.
        func segments(_ keys: [String]) -> CGFloat {
            let widest = keys.map { width(of: text("recurrence.custom." + $0), size: 11, .semibold) }.max() ?? 0
            return labelColumn + 6 + CGFloat(keys.count) * (widest + 4) + CGFloat(keys.count - 1) + 4
        }
        let quick = ["date.today", "date.tomorrow", "date.inAWeek", "date.nextMonday"].map(button).max() ?? 0
        let repeats =
            ["none", "daily", "weekdays", "weekly", "monthly", "yearly", "custom"]
            .map { button("recurrence.quick." + $0) }.max() ?? 0
        return [
            2 * quick + 6,
            labelColumn + 8 + 64 + 6 + button("date.noTime"),
            labelColumn + 8 + repeats + 14,
            // The spacer after the first button adds a gap of its own. "Insert" never stands beside "Remove Date".
            button("date.remove") + 12 + button("date.cancel") + 6 + button("date.set"),
            button("date.cancel") + 6 + button("date.insert"),
            segments(["from.due", "from.done"]),
            segments(["ends.never", "ends.onDate", "ends.afterCount"]),
        ]
    }

    private static func width(of text: String, size: CGFloat, _ weight: NSFont.Weight) -> CGFloat {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        return (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
    }
}
#endif
