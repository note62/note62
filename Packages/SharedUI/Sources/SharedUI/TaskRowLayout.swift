import SwiftUI

/// The row of a task. Its views are the marker, the text, the due date, the other details (the priority, the tags, the
/// repeat and the subtasks), the note link and an invisible measure of the note name.
///
/// Everything is in one line while the details are whole and the text has room; the text and the link share the rest
/// by `TaskRowWidths`. When less than `minimumTextWidth` would be left for the text, the details and the link go to a
/// second line under it (#1583). There the link is cut first, then the details from the last one, and the due date
/// last. The other details have to take any width: one without room gets none. A detail with a layout priority is more
/// important than the name of the note.
public struct TaskRowLayout: Layout {
    /// The least the text keeps beside the details: one word of usual length. A shorter text needs only its own width.
    public static let minimumTextWidth: CGFloat = 60
    /// The icon of the link and the gap after it (`NoteLink`).
    private static let linkIconWidth: CGFloat = 15.5
    /// The icon and a few letters: what the link keeps in the second line before the tags are cut.
    private static let shortLinkWidth: CGFloat = 56
    /// The least of a shortened tag that is worth showing.
    fileprivate static let stubWidth: CGFloat = 20
    private static let detailSpacing: CGFloat = 6
    private static let lineSpacing: CGFloat = 2

    private let spacing: CGFloat
    private let minHeight: CGFloat

    /// `minHeight` is the height of a row with one line; a row with two has the same space above and below.
    public init(spacing: CGFloat, minHeight: CGFloat = 0) {
        self.spacing = spacing
        self.minHeight = minHeight
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 400
        guard let row = Row(subviews) else { return CGSize(width: width, height: minHeight) }
        let height = max(minHeight, row.firstHeight(oneLine: oneLine(row, width: width) != nil))
        guard oneLine(row, width: width) == nil else { return CGSize(width: width, height: height) }
        return CGSize(width: width, height: height + Self.lineSpacing + row.detailsHeight)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let row = Row(subviews) else { return }
        func put(_ view: LayoutSubview, x: CGFloat, y: CGFloat, width: CGFloat?) {
            view.place(
                at: CGPoint(x: x, y: y), anchor: .leading, proposal: ProposedViewSize(width: width, height: nil))
        }
        func putDetails(x start: CGFloat, y: CGFloat, widths: [CGFloat]) {
            var x = start
            for (view, width) in zip(row.details, widths) {
                put(view, x: x, y: y, width: width)
                if width > 0 { x += width + Self.detailSpacing }
            }
        }
        let textX = bounds.minX + row.marker.width + spacing
        put(row.nameMeasure, x: bounds.minX, y: bounds.midY, width: 0)
        if let line = oneLine(row, width: bounds.width) {
            // The details follow the text; the link stays at the right end.
            put(row.markerView, x: bounds.minX, y: bounds.midY, width: row.marker.width)
            put(row.text, x: textX, y: bounds.midY, width: line.text)
            putDetails(x: textX + line.text + spacing, y: bounds.midY, widths: row.detailWidths)
            put(row.link, x: bounds.maxX - line.link, y: bounds.midY, width: line.link)
            return
        }
        let first = row.firstHeight(oneLine: false)
        let inset = max(0, (minHeight - first) / 2)
        let firstY = bounds.minY + inset + first / 2
        let secondY = bounds.maxY - inset - row.detailsHeight / 2
        let width = bounds.maxX - textX
        put(row.markerView, x: bounds.minX, y: firstY, width: row.marker.width)
        put(row.text, x: textX, y: firstY, width: min(row.textIdeal, width))
        let second = secondLine(row, width: width)
        putDetails(x: textX, y: secondY, widths: second.details)
        put(row.link, x: bounds.maxX - second.link, y: secondY, width: second.link)
    }

    /// The widths of the text and the link in one line; `nil` when the text would not have enough room.
    private func oneLine(_ row: Row, width: CGFloat) -> (text: CGFloat, link: CGFloat)? {
        let available = width - row.marker.width - 3 * spacing - row.detailsWidth
        guard available >= row.linkMinimum else { return nil }
        let share = TaskRowWidths.widths(
            available: available, textIdeal: row.textIdeal, linkIdeal: row.linkIdeal, linkMinimum: row.linkMinimum)
        guard share.text >= min(row.textIdeal, Self.minimumTextWidth) else { return nil }
        return (min(share.text, row.textIdeal), share.link)
    }

    /// The widths of the details and the link in the second line.
    private func secondLine(_ row: Row, width: CGFloat) -> (details: [CGFloat], link: CGFloat) {
        let room = max(0, width - spacing)
        // The tags give way to a short link, the due date and a set priority only to the icon of the link.
        let besideLink = room - min(row.linkMinimum, Self.shortLinkWidth)
        let important = min(row.importantWidth, room - Self.linkIconWidth)
        let details = min(row.detailsWidth, max(0, besideLink, important))
        var widths = row.detailWidths
        for index in widths.indices.reversed() {
            let missing = Self.sum(widths) - details
            guard missing > 0 else { break }
            let shorter = max(0, widths[index] - missing)
            // A tag cut to a letter or two says nothing, so it goes away; the date is there as long as it can.
            widths[index] = index > 0 && shorter < Self.stubWidth ? 0 : shorter
        }
        return (widths, min(row.linkIdeal, max(0, room - Self.sum(widths))))
    }

    /// The details with the gaps between them; one without a width has no gap either.
    private static func sum(_ widths: [CGFloat]) -> CGFloat {
        let shown = widths.filter { $0 > 0 }
        return shown.reduce(CGFloat(max(0, shown.count - 1)) * detailSpacing, +)
    }

    /// The views of a row and what they need.
    private struct Row {
        let markerView: LayoutSubview
        let text: LayoutSubview
        let link: LayoutSubview
        let nameMeasure: LayoutSubview
        let details: [LayoutSubview]
        let marker: CGSize
        let textSize: CGSize
        let linkSize: CGSize
        let linkMinimum: CGFloat
        let detailWidths: [CGFloat]
        let detailsHeight: CGFloat

        init?(_ subviews: Subviews) {
            guard subviews.count >= 5 else { return nil }
            (markerView, text) = (subviews[0], subviews[1])
            (link, nameMeasure) = (subviews[subviews.count - 2], subviews[subviews.count - 1])
            details = Array(subviews[2..<(subviews.count - 2)])
            marker = markerView.sizeThatFits(.unspecified)
            textSize = text.sizeThatFits(.unspecified)
            linkSize = link.sizeThatFits(.unspecified)
            linkMinimum = min(
                linkSize.width, TaskRowLayout.linkIconWidth + nameMeasure.sizeThatFits(.unspecified).width)
            let sizes = details.map { $0.sizeThatFits(.unspecified) }
            detailWidths = sizes.map(\.width)
            detailsHeight = max(linkSize.height, sizes.map(\.height).max() ?? 0)
        }

        var textIdeal: CGFloat { textSize.width }
        var linkIdeal: CGFloat { linkSize.width }
        var detailsWidth: CGFloat { TaskRowLayout.sum(detailWidths) }
        var importantWidth: CGFloat {
            TaskRowLayout.sum(zip(details, detailWidths).filter { $0.0.priority > 0 }.map(\.1))
        }

        func firstHeight(oneLine: Bool) -> CGFloat {
            let line = max(marker.height, textSize.height)
            return oneLine ? max(line, detailsHeight) : line
        }
    }
}

/// Texts in one line, such as the folder and the name of a note in a link. The first ones are cut first; what would be
/// left of a text as a letter or two is not shown.
public struct CutTextLayout: Layout {
    public init() {}

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let widths = widths(room: proposal.width ?? .infinity, subviews)
        let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        return CGSize(width: widths.reduce(0, +), height: height)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (view, width) in zip(subviews, widths(room: bounds.width, subviews)) {
            view.place(
                at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width
        }
    }

    /// The last text takes its width first.
    private func widths(room: CGFloat, _ subviews: Subviews) -> [CGFloat] {
        var room = room
        let widths = subviews.reversed().map { view in
            let ideal = view.sizeThatFits(.unspecified).width
            // A cut text is narrower than its room; without its own width there would be a gap after it.
            let cut = view.sizeThatFits(ProposedViewSize(width: room, height: nil)).width
            let width = ideal <= room + 0.5 ? ideal : (cut < TaskRowLayout.stubWidth ? 0 : min(cut, room))
            // The texts before a cut one get nothing: a piece of a folder without the name of the note says nothing.
            room = ideal <= room + 0.5 ? max(0, room - width) : 0
            return width
        }
        return widths.reversed()
    }
}
