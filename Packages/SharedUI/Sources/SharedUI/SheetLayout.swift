#if os(macOS)
import SwiftUI

/// The layout of a dialog that explains something and asks for something: the title above, the controls below and the
/// texts between them. In a sheet lower than its content only the texts scroll, so that the title, the fields and
/// the buttons are always whole (#1534).
public struct SheetLayout<Texts: View, Controls: View>: View {
    private let title: Text
    private let texts: Texts
    private let controls: Controls

    public init(title: Text, @ViewBuilder texts: () -> Texts, @ViewBuilder controls: () -> Controls) {
        self.title = title
        self.texts = texts()
        self.controls = controls()
    }

    public var body: some View {
        SheetHeight { content }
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
            .frame(minHeight: 60)
            controls
        }
        .padding(24)
    }
}

/// The height of the content, never more. Content up to `rigid` keeps its height, so that a sheet grows with it (the
/// password after Touch ID); only taller content shrinks to the height the sheet offers.
private struct SheetHeight: Layout {
    /// Below the lowest window of the app (440 points).
    private let rigid: CGFloat = 420

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        var size = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        guard let offered = proposal.height, offered < size.height else { return size }
        let least = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: 0)).height
        size.height = max(offered, least, min(size.height, rigid))
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
#endif
