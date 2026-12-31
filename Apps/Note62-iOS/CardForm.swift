import SharedUI
import SwiftUI
import UIKit

/// A form on the page of the theme with its sections on cards in the colors of the theme (docs/09, #1689). Every form of
/// the app is one; the `Form` of the system has gray cards in every theme.
struct CardForm<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        Form { CardRows { content } }.modifier(CardPage())
    }
}

/// A list with the cards of ``CardForm``.
struct CardList<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        List { CardRows { content } }.modifier(CardPage())
    }
}

private struct CardRows<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.themePalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isOnColoredPanel) private var isOnColoredPanel

    var body: some View {
        if isOnColoredPanel {
            // The panel has its own color and the texts for it.
            content.listRowBackground(Color.clear)
        } else {
            let card = palette.formCard(increasedContrast: contrast == .increased)
            Group { content }
                .listRowSeparator(.hidden)
                .listRowBackground(CardRowBackground(card: card, lineWidth: contrast == .increased ? 1 : nil))
                // The levels of the system (`.secondary`) are the colors of the theme, too.
                .foregroundStyle(card.palette.text, card.palette.muted, card.palette.muted)
                .tint(card.palette.accent)
                .environment(\.themePalette, card.palette)
                .environment(\.stateColors, card.palette.readableStateColors)
        }
    }
}

/// The card behind one row. The row draws the lines itself, because a `List` keeps the first tint of its separators
/// (#1336).
private struct CardRowBackground: View {
    let card: ThemePalette.FormCard
    /// `nil` is a hairline.
    let lineWidth: CGFloat?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        card.fill.overlay(CardOutline(color: UIColor(card.line), width: lineWidth ?? 1 / displayScale))
    }
}

/// The part of the outline of a card that belongs to one row, with the line under the row.
private struct CardOutline: UIViewRepresentable {
    let color: UIColor
    let width: CGFloat

    func makeUIView(context: Context) -> CardOutlineView { CardOutlineView() }

    func updateUIView(_ view: CardOutlineView, context: Context) {
        view.outline.borderColor = color.cgColor
        view.outline.borderWidth = width
        view.setNeedsLayout()
    }
}

/// SwiftUI does not say which row of a section is the first or the last one, its cell does: only the corners of the card
/// are round there.
private final class CardOutlineView: UIView {
    let outline = CALayer()
    private var rows: NSKeyValueObservation?

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        outline.cornerCurve = .continuous
        layer.addSublayer(outline)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func ancestor<View: UIView>(_ type: View.Type) -> View? {
        sequence(first: self as UIView, next: \.superview).lazy.compactMap { $0 as? View }.first
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // A row that is added or removed can make another one the first or the last.
        rows =
            window == nil
            ? nil
            : ancestor(UICollectionView.self)?.observe(\.contentSize) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.setNeedsLayout() }
            }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let cell = ancestor(UICollectionViewCell.self) else { return }
        let top = cell.effectiveRadius(corner: .topLeft)
        let bottom = cell.effectiveRadius(corner: .bottomLeft)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The row above draws the line between the two: the upper edge of this one is out of the cell, which clips it.
        let hidden = top > 0 ? 0 : outline.borderWidth
        outline.frame = CGRect(x: 0, y: -hidden, width: bounds.width, height: bounds.height + hidden)
        outline.cornerRadius = max(top, bottom)
        outline.maskedCorners = []
        if top > 0 { outline.maskedCorners.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
        if bottom > 0 { outline.maskedCorners.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
        CATransaction.commit()
    }
}

private struct CardPage: ViewModifier {
    @Environment(\.themePalette) private var palette
    @Environment(\.isOnColoredPanel) private var isOnColoredPanel

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(isOnColoredPanel ? Color.clear : palette.formCard().page)
    }
}
