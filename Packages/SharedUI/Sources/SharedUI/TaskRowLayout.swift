import SwiftUI

/// The row of a task: marker, text, details, note link and an invisible measure of the note name. The marker keeps
/// its size, the details too unless they do not fit next to the link; the text and the link share the rest by
/// `TaskRowWidths`.
public struct TaskRowLayout: Layout {
    private let spacing: CGFloat
    /// The icon of the link and the gap after it (`NoteLink`).
    private static let linkIconWidth: CGFloat = 15.5

    public init(spacing: CGFloat) {
        self.spacing = spacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let height = subviews.prefix(4).map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        return CGSize(width: proposal.width ?? 400, height: height)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 5 else { return }
        let marker = subviews[0].sizeThatFits(.unspecified)
        let linkIdeal = subviews[3].sizeThatFits(.unspecified).width
        let linkMinimum = min(linkIdeal, Self.linkIconWidth + subviews[4].sizeThatFits(.unspecified).width)
        let room = bounds.width - marker.width - 3 * spacing
        // The details give way only when they do not fit next to the shortest link.
        let detailsIdeal = subviews[2].sizeThatFits(.unspecified).width
        let detailsWidth = min(detailsIdeal, max(0, room - linkMinimum))
        let share = TaskRowWidths.widths(
            available: room - detailsWidth,
            textIdeal: subviews[1].sizeThatFits(.unspecified).width,
            linkIdeal: linkIdeal,
            linkMinimum: linkMinimum)
        func put(_ view: LayoutSubview, at x: CGFloat, width: CGFloat?) {
            view.place(
                at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                proposal: ProposedViewSize(width: width, height: bounds.height))
        }
        // The details follow the text; the link stays at the right end.
        let textWidth = min(share.text, subviews[1].sizeThatFits(.unspecified).width)
        put(subviews[0], at: bounds.minX, width: marker.width)
        put(subviews[1], at: bounds.minX + marker.width + spacing, width: textWidth)
        // Details that fit are asked for no width: a stack given exactly what it needs offers its parts equal shares
        // and cuts a date that is a point wider than its share (#1580).
        put(
            subviews[2], at: bounds.minX + marker.width + textWidth + 2 * spacing,
            width: detailsWidth < detailsIdeal ? detailsWidth : nil)
        put(subviews[3], at: bounds.maxX - share.link, width: share.link)
        put(subviews[4], at: bounds.minX, width: 0)
    }
}

/// The details of a task in its row: the due date, then the priority, the tags, the repeat and the subtasks. When they
/// do not fit, the date is cut last.
public struct TaskRowDetails<Due: View, Others: View>: View {
    private let due: Due
    private let others: Others

    public init(@ViewBuilder due: () -> Due, @ViewBuilder others: () -> Others) {
        self.due = due()
        self.others = others()
    }

    public var body: some View {
        HStack(spacing: 6) {
            due.layoutPriority(1)
            others
        }
    }
}
