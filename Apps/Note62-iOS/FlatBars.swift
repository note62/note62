import SharedUI
import SwiftUI
import ThemeKit

// The bars of the iPhone and the iPad (docs/09, "Lišty"): opaque in the color of the frame with a hairline, the
// buttons on them without the glass plates of the system. Every screen with a bar and every item of a bar goes
// through this file; `BarRulesSourceTests` checks it.

/// A toolbar item without the shared glass plate.
struct FlatToolbarItem<Content: View>: ToolbarContent {
    var placement: ToolbarItemPlacement = .automatic
    @ViewBuilder let content: () -> Content

    var body: some ToolbarContent {
        ToolbarItem(placement: placement, content: content).sharedBackgroundVisibility(.hidden)
    }
}

/// A group of toolbar items without the shared glass plate.
struct FlatToolbarItemGroup<Content: View>: ToolbarContent {
    var placement: ToolbarItemPlacement = .automatic
    @ViewBuilder let content: () -> Content

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: placement, content: content).sharedBackgroundVisibility(.hidden)
    }
}

private struct FlatBar: ViewModifier {
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        // Over a gradient the bar paints nothing: the gradient of the screen or of the column goes under it.
        if palette.paintsGradient {
            content
        } else {
            let fill = palette.scoped(to: .toolbar).chrome
            content
                .toolbarBackground(fill, for: .navigationBar, .bottomBar)
                .toolbarBackgroundVisibility(.visible, for: .navigationBar, .bottomBar)
                .toolbarColorScheme(palette.colorScheme, for: .navigationBar, .bottomBar)
                .overlay(alignment: .top) { ThinDivider(palette: palette) }
        }
    }
}

extension View {
    /// The bar of a screen of a navigation stack; on the screen itself, not on the stack.
    func flatBar() -> some View { modifier(FlatBar()) }
}
