import SharedUI
import SwiftUI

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

/// The card behind one row: its corners follow the ones of the section, so that the outline goes around the whole card
/// and between two rows it is the line that divides them. The row draws the lines itself, because a `List` keeps the
/// first tint of its separators (#1336).
private struct CardRowBackground: View {
    let card: ThemePalette.FormCard
    /// `nil` is a hairline.
    let lineWidth: CGFloat?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let shape = ConcentricRectangle()
        shape
            .fill(card.fill)
            // The outer half of the stroke is cut off, because the shape has no `strokeBorder`.
            .overlay(shape.stroke(card.line, lineWidth: 2 * (lineWidth ?? 1 / displayScale)))
            .clipShape(shape)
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
