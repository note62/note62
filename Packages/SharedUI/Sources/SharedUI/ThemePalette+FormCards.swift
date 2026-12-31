import SwiftUI
import ThemeKit

// The cards of the forms of the iPhone and the iPad (docs/09, docs/14, #1689): the grouped rows of Settings and of the
// sheets, in the colors of the theme instead of the gray of the system.

extension ThemePalette {
    /// A card of a form, with what is drawn on it.
    public struct FormCard: Sendable {
        /// The colors on the card: texts, icons, switches and errors that read on it. Its page is the one of the form.
        public let palette: ThemePalette
        /// The outline of the card and the lines between its rows.
        public let line: Color
        /// The color behind the cards.
        public let page: Color
        let lineRGBA: RGBA
        let pageRGBA: RGBA

        public var fill: Color { palette.background }
        var fillRGBA: RGBA { palette.base }
    }

    /// The card has the color of the bars (`chrome`), as in the settings of the Mac; in a dialog with a color of its own
    /// (`dialog.bg`) it is a shade of that color.
    /// - Parameter increasedContrast: the outline and the lines hold 3 : 1 on the card and on the page behind it.
    public func formCard(increasedContrast: Bool = false) -> FormCard {
        let page = scoped(to: .page)
        let isDialog = page.base != resolved[.background].withAlpha(1)
        let color = (isDialog ? page.members.text.withAlpha(0.04) : resolved[.chrome]).composited(over: page.base)
        let palette = page.onOpaque(color)
        let grounds = [color, page.base]
        let border = resolved[.border].composited(over: color)
        let line: RGBA
        if increasedContrast {
            line =
                [border, palette.members.faint, palette.members.muted].first {
                    Self.worstRatio($0, on: grounds) >= Contrast.aaLargeText
                } ?? palette.members.text
        } else {
            line = border
        }
        return FormCard(palette: palette, line: line.color, page: page.base.color, lineRGBA: line, pageRGBA: page.base)
    }
}
