/// The room of the folder path at the left of the bar of the note on the iPad (docs/09, "iPad"). The bar squeezes a
/// text that can be truncated down to a few letters even where there is room, so the path gets a width of its own.
public enum NoteBarPath {
    /// Less than this shows too few letters of a path to be worth it (points at the default text size).
    public static let minimumWidth: Double = 140
    /// What the bar keeps free at its ends and between its items.
    static let margins: Double = 16

    /// The bar and what it holds beside the path, in points.
    public struct Bar: Equatable, Sendable {
        public var width: Double
        /// The buttons at the left, before the path.
        public var leading: Double
        /// The title with the arrow of its menu.
        public var title: Double
        /// The items at the right.
        public var trailing: Double
        /// How much larger than the default the text of the bar is.
        public var textScale: Double

        public init(width: Double, leading: Double, title: Double, trailing: Double, textScale: Double = 1) {
            self.width = width
            self.leading = leading
            self.title = title
            self.trailing = trailing
            self.textScale = textScale
        }
    }

    /// The room of the title between the buttons of the bar. A longer title pushes them into the overflow button of
    /// the system, so the app shortens it itself (#1420). The system keeps the title in the middle of the bar, so
    /// the wider side counts twice.
    public static func titleRoom(width: Double, leading: Double, trailing: Double) -> Double {
        width - max(leading, trailing) * 2 - margins * 2
    }

    /// `title` cut at its end with an ellipsis so that `measure` of it fits `room`; itself when it fits or when the
    /// room is not known yet.
    public static func shortened(_ title: String, room: Double, measure: (String) -> Double) -> String {
        guard room > 0, measure(title) > room else { return title }
        // The longest beginning that fits.
        var fits = 0
        var tooLong = title.count
        while fits + 1 < tooLong {
            let middle = (fits + tooLong) / 2
            if measure(cut(title, to: middle)) <= room { fits = middle } else { tooLong = middle }
        }
        return cut(title, to: max(fits, 1))
    }

    private static func cut(_ title: String, to count: Int) -> String {
        var head = title.prefix(count)
        while head.last?.isWhitespace == true { head = head.dropLast() }
        return head + "…"
    }

    /// The width the path is given: its own when it fits, else what is left of it to truncate in the middle;
    /// `nil` leaves it out.
    public static func width(_ bar: Bar, path: Double) -> Double? {
        guard bar.width > 0, path > 0 else { return nil }
        // The title is in the middle of the bar unless the items at the right push it to the left.
        let beforeTitle = min((bar.width - bar.title) / 2, bar.width - bar.title - bar.trailing)
        let room = beforeTitle - bar.leading - margins
        if path <= room { return path }
        return room >= minimumWidth * max(bar.textScale, 1) ? room.rounded(.down) : nil
    }
}
