#if canImport(AppKit)
import SwiftUI

/// Chips and buttons in rows (#1579): a new row starts when the next one does not fit. One that is wider than the
/// whole row gets the width of the row.
public struct FlowRows: Layout {
    private let spacing: CGFloat
    private let rowSpacing: CGFloat
    private let isCentered: Bool
    private let isLastAtEnd: Bool

    /// `isCentered` puts the views of a row on its middle line, as a stack does; otherwise they start at its top.
    /// `isLastAtEnd` puts the last view at the right end while everything fits into one row.
    public init(
        spacing: CGFloat, rowSpacing: CGFloat? = nil, isCentered: Bool = false, isLastAtEnd: Bool = false
    ) {
        self.spacing = spacing
        self.rowSpacing = rowSpacing ?? spacing
        self.isCentered = isCentered
        self.isLastAtEnd = isLastAtEnd
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrange(width: bounds.width, subviews: subviews).frames
        for (subview, frame) in zip(subviews, frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: Self.proposal(frame.width, of: subview))
        }
    }

    private static func proposal(_ width: CGFloat, of subview: LayoutSubview) -> ProposedViewSize {
        subview.sizeThatFits(.unspecified).width > width ? ProposedViewSize(width: width, height: nil) : .unspecified
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        var rows: [[CGRect]] = []
        var right: CGFloat = 0
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if let last = rows.last?.last, last.maxX + spacing + size.width <= width {
                rows[rows.count - 1].append(CGRect(origin: CGPoint(x: last.maxX + spacing, y: 0), size: size))
            } else {
                rows.append([CGRect(origin: .zero, size: size)])
            }
            right = max(right, rows.last?.last?.maxX ?? 0)
        }
        if isLastAtEnd, rows.count == 1, width.isFinite, let last = rows[0].last {
            rows[0][rows[0].count - 1].origin.x = width - last.width
            right = width
        }
        var frames: [CGRect] = []
        var y: CGFloat = 0
        for row in rows {
            let height = row.map(\.height).max() ?? 0
            if y > 0 { y += rowSpacing }
            frames += row.map { $0.offsetBy(dx: 0, dy: y + (isCentered ? (height - $0.height) / 2 : 0)) }
            y += height
        }
        return (CGSize(width: right, height: y), frames)
    }
}

/// A title with a choice at the right end (#1579). In a narrow view the choice loses its label first; then it goes
/// under the title, with the label where it fits.
public struct TitleAndChoice<Title: View, Choice: View>: View {
    private let title: Title
    private let choice: (_ showsLabel: Bool) -> Choice

    public init(@ViewBuilder title: () -> Title, @ViewBuilder choice: @escaping (_ showsLabel: Bool) -> Choice) {
        self.title = title()
        self.choice = choice
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            row(showsLabel: true)
            row(showsLabel: false)
            column(showsLabel: true)
            column(showsLabel: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(showsLabel: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            title
            Spacer(minLength: 0)
            // The row is used only when all of it fits; without its own width the stack could still cut the label.
            choice(showsLabel).fixedSize(horizontal: true, vertical: false)
        }
    }

    private func column(showsLabel: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) { title }
            choice(showsLabel)
        }
    }
}

/// Gives a view the width it needs, at most `width`; `frame(maxWidth:)` would take all of it (#1579).
public struct WidthLimit: Layout {
    private let width: CGFloat

    public init(_ width: CGFloat) {
        self.width = width
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(limited(proposal)) ?? .zero
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }

    private func limited(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: min(proposal.width ?? width, width), height: proposal.height)
    }
}
#endif
