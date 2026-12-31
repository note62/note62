import SwiftUI
import ThemeKit

/// The "N overdue" badge of the status bar: a light red pill with a dark red text in every mode, so it reads on a bar
/// of any color (#955, #1304), or the pair of a theme that sets `overdue`.
public struct OverdueBadge<Content: View>: View {
    private let content: Content
    @Environment(\.overdueBadge) private var look

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    /// Adds no height: the pill is as high as the text, so the bar keeps its height (the caller's own padding and
    /// height stay as they were).
    public var body: some View {
        content
            .foregroundStyle(look.text)
            .padding(.horizontal, 5)
            .background(RoundedRectangle(cornerRadius: look.radius).fill(look.fill))
    }
}

/// The colors and the corner of the badge. The text reads on the fill at more than 4.5 : 1.
public struct OverdueBadgeLook: Equatable, Sendable {
    let fill: Color
    let text: Color
    let radius: CGFloat

    init(pair: ThemePalette.Pair, radius: CGFloat) {
        fill = pair.fill
        text = pair.label
        self.radius = radius
    }
}

extension EnvironmentValues {
    /// The look of the overdue badge, set with the palette of a part of the window.
    @Entry public var overdueBadge = ThemePalette.fallback.overdueBadge
}
