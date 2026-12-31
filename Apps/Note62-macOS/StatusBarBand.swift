import SharedUI
import SwiftUI
import ThemeKit

// The looks of the status bar (`style.statusBar`, docs/14): what is behind the parts and where the ribbon ends.

/// The band behind the whole bar: under everything or beside the ribbon. In the look `panels` there is none, each
/// part has the colors of its panel (`statusBarPart`).
struct StatusBarBand: ViewModifier {
    @Environment(\.chrome) private var chrome
    @AppStorage(RibbonLabels.storageKey) private var ribbonLabels = RibbonLabels.shownByDefault

    private var ribbon: RibbonMetrics { RibbonMetrics(showsLabels: ribbonLabels, style: chrome.style) }

    func body(content: Content) -> some View {
        let look = chrome.style.statusBar
        Group {
            if look == .panels { content } else { content.chromeArea(.statusBar) }
        }
        .padding(.leading, look.ribbonReachesBottom ? ribbon.width : 0)
    }
}

extension View {
    /// The ribbon goes on beside the status bar down to the edge of the window where the look wants it.
    func reachesBottom(under look: ThemeStyle.StatusBar) -> some View {
        padding(.bottom, look.ribbonReachesBottom ? -WindowStatusBar.height : 0)
    }

    /// The colors of the panel over a part of the status bar, in the look `panels` only.
    func statusBarPart(_ part: StatusBarPart, content: ColumnContent) -> some View {
        modifier(StatusBarPartColors(part: part, column: content))
    }
}

private struct StatusBarPartColors: ViewModifier {
    let part: StatusBarPart
    let column: ColumnContent
    @Environment(\.windowPalettes) private var palettes

    func body(content: Content) -> some View {
        if palettes.frame.style.statusBar == .panels {
            let palette = palettes.palette(for: .statusBarPart(part, column))
            content
                .foregroundStyle(palette.muted)
                .tint(palette.accent)
                .environment(\.chrome, palette)
                .frame(maxHeight: .infinity)
                .background(palette.statusBarFill(of: part).style)
        } else {
            content
        }
    }
}
