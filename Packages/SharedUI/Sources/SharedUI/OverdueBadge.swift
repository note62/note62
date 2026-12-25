import SwiftUI
import ThemeKit

/// The "N overdue" badge of the status bar: a light red pill with a dark red text, the same in every theme and mode,
/// so it reads on a bar of any color (#955, #1304).
public struct OverdueBadge<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    /// Adds no height: the pill is as high as the text, so the bar keeps its height (the caller's own padding and
    /// height stay as they were).
    public var body: some View {
        content
            .foregroundStyle(OverdueBadgeColors.text.color)
            .padding(.horizontal, 5)
            .background(RoundedRectangle(cornerRadius: 5).fill(OverdueBadgeColors.fill.color))
    }
}

/// The colors of the badge. The text reads on the fill at more than 4.5 : 1.
enum OverdueBadgeColors {
    static let fill = RGBA(red8: 0xFF, green8: 0xB4, blue8: 0xA8)
    static let text = RGBA(red8: 0x8A, green8: 0x1F, blue8: 0x14)
}
