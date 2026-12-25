import IconKit
import SwiftUI

// The palette of a part of the window belongs to the part itself. What is presented from the rail or the sidebar (a
// sheet, a popover, the item lifted by a drag or a long press) is a surface of its own and starts from the palette of
// the page: the colors of a part are chosen for its background, which the surface does not have.

extension View {
    /// The content of a sheet, a cover or a popover: the palette of the page, whatever part presented it.
    public func onPagePalette() -> some View {
        transformEnvironment(\.themePalette) { $0 = $0.scoped(to: .page) }
    }
}

/// A row lifted out of a part with a gradient, on its own page: its name with its icon. The system would lift the
/// row itself, whose colors read only on the gradient it left.
public struct LiftedItem: View {
    private let title: String
    private let icon: AppIcon
    let page: ThemePalette

    /// - Parameter palette: the palette of where the item is lifted from.
    public init(title: String, icon: AppIcon, palette: ThemePalette) {
        self.title = title
        self.icon = icon
        page = palette.scoped(to: .page)
    }

    public var body: some View {
        HStack(spacing: 8) {
            AppIconView(icon).foregroundStyle(page.muted).accessibilityHidden(true)
            Text(verbatim: title).foregroundStyle(page.text).lineLimit(2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: 320, alignment: .leading)
        .background(page.background)
    }
}
