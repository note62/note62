import SharedUI
import SwiftUI
import ThemeKit

extension View {
    /// A sheet of the root of a window (a place outside `preferredColorScheme` of the scene): the content gets the
    /// scheme of the mode of the app and a palette worked out from that very scheme (#971). The background, the texts
    /// and the AppKit controls (a checkbox) then all come from the same appearance and the same palette; without it
    /// a sheet in a forced mode was drawn with the dark panel of the palette and the controls and texts of the
    /// system appearance.
    func themedSheet() -> some View {
        modifier(ThemedSheet())
    }
}

private struct ThemedSheet: ViewModifier {
    @Environment(AppearanceModel.self) private var appearance

    func body(content: Content) -> some View {
        SheetPalette(content: content)
            .preferredColorScheme(appearance.preferredColorScheme)
    }
}

/// Reads the scheme *below* `preferredColorScheme`, so the palette is the one of the scheme the sheet really shows.
private struct SheetPalette<Content: View>: View {
    let content: Content
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let active = appearance.active(colorScheme, contrast)
        // The palette is set outside `solidPopover`, so that it paints the sheet and gives its controls the scheme of
        // this palette, not of the one the sheet inherits from the root of the window (#1000).
        content
            .solidPopover(pinsScheme: false)
            .environment(\.chrome, ChromePalette(active))
            .tint(active.tint)
    }
}
