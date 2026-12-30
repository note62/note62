#if os(macOS)
import SwiftUI

/// The layout of a dialog that explains something and asks for something: the title above, the controls below and the
/// texts between them. In a sheet lower than its content only the texts scroll, so that the title, the fields and
/// the buttons are always whole (#1534).
public struct SheetLayout<Texts: View, Controls: View>: View {
    private let title: Text
    private let texts: Texts
    private let controls: Controls
    private let rigidHeight: CGFloat

    /// `rigidHeight`: content up to this height does not shrink, so that a sheet grows with it (the password after
    /// Touch ID). The default lies below the lowest window of the app (440 points).
    public init(
        title: Text, rigidHeight: CGFloat = 420, @ViewBuilder texts: () -> Texts, @ViewBuilder controls: () -> Controls
    ) {
        self.rigidHeight = rigidHeight
        self.title = title
        self.texts = texts()
        self.controls = controls()
    }

    public var body: some View {
        SheetHeight(rigid: rigidHeight) { content }
            .frame(width: 440)
            .presentationSizing(.fitted)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            title.font(.headline).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) { texts }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicatorsFlash(onAppear: true)
            controls
        }
        .padding(24)
    }
}

/// The height of the content, never more. Content above `rigid` shrinks to the height the sheet offers, down to a few
/// lines of the texts.
private struct SheetHeight: Layout {
    let rigid: CGFloat
    private let leastTexts: CGFloat = 60

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        var size = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        guard let offered = proposal.height, offered < size.height else { return size }
        let least = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: 0)).height + leastTexts
        size.height = max(offered, min(size.height, max(least, rigid)))
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
#endif
