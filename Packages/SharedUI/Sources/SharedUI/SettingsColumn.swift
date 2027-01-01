#if os(macOS)
import SwiftUI

extension View {
    /// The color of the list on the left of the Settings window (docs/09, #1706), which goes on under the title bar up
    /// to the top edge of the window.
    ///
    /// Only the color is drawn there, over the top edge of the content: the window, its title bar and the list keep
    /// their places (no `fullSizeContentView`). The title bar is transparent and lies above the content, so its
    /// buttons and title are drawn over the color and it is still the bar that is clicked and dragged.
    public func settingsColumn(_ color: Color) -> some View {
        background {
            color
                .padding(.top, -SettingsWindowLayout.columnOverhang)
                .allowsHitTesting(false)
        }
    }
}
#endif
