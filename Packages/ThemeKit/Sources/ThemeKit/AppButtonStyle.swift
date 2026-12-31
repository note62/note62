#if canImport(SwiftUI)
import SwiftUI

/// The colors of the buttons of the app, from the tokens of the theme (docs/14).
public struct AppButtonColors: Sendable {
    public var text: Color
    public var muted: Color
    public var accent: Color
    /// The fill of the primary button and its label (the accent and white unless the theme or the
    /// surface needs others).
    public var accentFill: Color
    public var onAccentFill: Color
    /// Text on `accentSoft`.
    public var accentText: Color
    public var accentSoft: Color
    public var border: Color
    public var hover: Color
    /// The fill of a button that is not prominent, in place of its outline (`button: soft` of the theme).
    public var soft: Color?
    /// The radii of the theme.
    public var corners: ThemeStyle.Corners
    /// The font of the button at a size (the app gives the font of the theme).
    public var font: @Sendable (CGFloat, Font.Weight) -> Font

    public init(
        text: Color, muted: Color, accent: Color, accentText: Color, accentSoft: Color, border: Color, hover: Color,
        accentFill: Color? = nil, onAccentFill: Color = .white, soft: Color? = nil,
        corners: ThemeStyle.Corners = .standard,
        font: @escaping @Sendable (CGFloat, Font.Weight) -> Font = { .system(size: $0, weight: $1) }
    ) {
        self.text = text
        self.muted = muted
        self.accent = accent
        self.accentFill = accentFill ?? accent
        self.onAccentFill = onAccentFill
        self.soft = soft
        self.corners = corners
        self.accentText = accentText
        self.accentSoft = accentSoft
        self.border = border
        self.hover = hover
        self.font = font
    }

    public init(tokens: ResolvedTokens) {
        let text = tokens[.text].color
        self.init(
            text: text, muted: tokens[.textMuted].color, accent: tokens[.accent].color,
            accentText: tokens[.dateFG].color, accentSoft: tokens[.dateBG].color, border: tokens[.border].color,
            hover: text.opacity(0.06), accentFill: tokens[.prominentBG].color,
            onAccentFill: Self.prominentLabel(tokens).color,
            soft: tokens.style.button == .soft ? Self.softFill(tokens).color : nil, corners: tokens.style.corners)
    }

    /// The label of the primary button: the one of the theme when it reads on the fill as it is drawn on the page, else
    /// black or white, whichever reads better.
    static func prominentLabel(_ tokens: ResolvedTokens) -> RGBA {
        // Without a prominent color of the theme the label stays white, as it always was here.
        guard tokens.sets(.prominentBG) || tokens.sets(.prominentFG) else { return .white }
        let fill = tokens[.prominentBG].composited(over: tokens[.background].withAlpha(1))
        func ratio(_ label: RGBA) -> Double { Contrast.ratio(label.composited(over: fill), fill) }
        let own = tokens[.prominentFG]
        if ratio(own) >= Contrast.aaNormalText { return own }
        return ratio(.white) >= ratio(.black) ? .white : .black
    }

    /// The fill of a soft button: `control.bg` when the text reads on it, else a tint of the text.
    static func softFill(_ tokens: ResolvedTokens) -> RGBA {
        let fill = tokens[.controlBG].composited(over: tokens[.background].withAlpha(1))
        let reads = Contrast.ratio(tokens[.text].composited(over: fill), fill) >= Contrast.aaNormalText
        return reads ? tokens[.controlBG] : tokens[.text].withAlpha(0.08)
    }
}

/// The one style of the buttons of the app (docs/09): a rounded rectangle with a small radius, 24 pt high, the same
/// for the filters of a view, the quick choices of the date picker and its buttons. All colors come from the theme,
/// the background is solid (no translucent material).
public struct AppButtonStyle: ButtonStyle {
    public enum Kind: Sendable {
        /// An outlined button, or one with a soft fill (`button` of the theme).
        case secondary
        /// A filter that is on: tinted with the accent.
        case selected
        /// The main button of a dialog: filled with the prominent color, which is the accent unless the theme sets it.
        case primary
        /// Text only, no outline.
        case text
    }

    public static let height: CGFloat = 24
    /// The one button a screen is about (Unlock with Face ID) has more space inside.
    public static let roomyHeight: CGFloat = 36
    /// In the look `standard` of the theme (`ThemeStyle.Corners`).
    public static let radius: CGFloat = 6

    let kind: Kind
    let colors: AppButtonColors
    let isRoomy: Bool

    public init(_ kind: Kind = .secondary, colors: AppButtonColors, isRoomy: Bool = false) {
        self.kind = kind
        self.colors = colors
        self.isRoomy = isRoomy
    }

    public func makeBody(configuration: Configuration) -> some View {
        StyledButton(configuration: configuration, kind: kind, colors: colors, isRoomy: isRoomy)
    }

    private struct StyledButton: View {
        let configuration: Configuration
        let kind: Kind
        let colors: AppButtonColors
        let isRoomy: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled
        #if os(iOS)
        // iPhone and iPad: the button grows with the text size of the system (at Large it is 12 and 24 pt).
        @ScaledMetric(relativeTo: .caption) private var textSize: CGFloat = 12
        @ScaledMetric(relativeTo: .caption) private var baseHeight: CGFloat = AppButtonStyle.height
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize
        // A label with no room for one line (a long one in another language) takes a second one.
        private var lineLimit: Int { dynamicTypeSize.isAccessibilitySize ? 3 : 2 }
        #else
        private let textSize: CGFloat = 12
        private let baseHeight = AppButtonStyle.height
        private let lineLimit = 1
        #endif

        private var height: CGFloat {
            isRoomy ? baseHeight * AppButtonStyle.roomyHeight / AppButtonStyle.height : baseHeight
        }

        var body: some View {
            let shape = colors.corners.rect(AppButtonStyle.radius)
            configuration.label
                .font(colors.font(textSize, .medium))
                .foregroundStyle(foreground)
                .lineLimit(lineLimit)
                .multilineTextAlignment(.center)
                .padding(.horizontal, isRoomy ? 20 : 10)
                .padding(.vertical, lineLimit == 1 ? 0 : 4)
                .frame(minHeight: height, maxHeight: lineLimit == 1 ? height : nil)
                .background(shape.fill(background))
                .background(shape.fill(kind == .secondary ? colors.soft ?? .clear : .clear))
                .overlay(shape.strokeBorder(border))
                .contentShape(shape)
                .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
                .onHover { hovering = $0 }
        }

        private var foreground: Color {
            switch kind {
            case .secondary: colors.text
            case .selected: colors.accentText
            case .primary: colors.onAccentFill
            case .text: colors.muted
            }
        }

        private var background: Color {
            switch kind {
            case .secondary, .text: hovering ? colors.hover : .clear
            case .selected: colors.accentSoft
            case .primary: colors.accentFill.opacity(hovering ? 0.88 : 1)
            }
        }

        private var border: Color {
            switch kind {
            case .secondary: colors.soft == nil ? colors.border : .clear
            case .selected: colors.accent
            case .primary, .text: .clear
            }
        }
    }
}
#endif
