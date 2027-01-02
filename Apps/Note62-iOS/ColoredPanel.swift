import SharedUI
import SwiftUI
import ThemeKit

// The panel beside the note in the colors `inspector.*` of a theme (docs/09, docs/14). Without them nothing here is
// used and the panel keeps the colors of the page.

extension EnvironmentValues {
    /// The view lies on the colored panel: what paints a background of the system elsewhere lets the panel through.
    @Entry var isOnColoredPanel = false
}

/// The size of the icons of a strip.
enum IconStripSize {
    /// The panel of the iPad: a tile of 44 x 44 pt, which is the touch area too.
    case panel
    /// A strip over the width of the phone, 48 pt high: the icons share the width, and the tile of 56 x 34 pt gets
    /// narrower before it would touch its neighbour.
    case phone

    static let phoneHeight: CGFloat = 48
}

/// An icon of a strip that chooses what is under it: the right panel of the iPad and the lists of Notes on the iPhone.
struct IconStripTab: View {
    let symbol: AppIcon
    let title: LocalizedStringKey
    let isSelected: Bool
    let color: Color
    /// The icon and the tile while it is selected.
    let active: (icon: Color, tile: Color)
    var size = IconStripSize.panel
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            IconStripIcon(
                symbol: symbol, color: isSelected ? active.icon : color, tile: isSelected ? active.tile : nil,
                size: size)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct IconStripIcon: View {
    let symbol: AppIcon
    let color: Color
    var tile: Color?
    var size = IconStripSize.panel
    @Environment(\.themePalette) private var palette

    var body: some View {
        let icon = AppIconView(symbol).foregroundStyle(color)
        switch size {
        case .panel:
            icon.frame(width: 44, height: 44).background { shape }.contentShape(Rectangle())
        case .phone:
            icon.frame(maxWidth: 56, minHeight: 34)
                .background { shape }
                .padding(.horizontal, 2)
                .frame(maxWidth: .infinity, minHeight: IconStripSize.phoneHeight)
                .contentShape(Rectangle())
        }
    }

    @ViewBuilder private var shape: some View {
        if let tile { palette.rect(8).fill(tile) }
    }
}

/// The icons of the parts, as on the Mac, and the button that hides the panel. A segmented control of the system cannot
/// take the colors of the theme.
struct ColoredPanelTabs: View {
    let panel: SidePanelModel
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(spacing: 2) {
            ForEach(SidePanelPart.allCases) { tab($0) }
            Spacer(minLength: 0)
            Button {
                panel.close()
            } label: {
                IconStripIcon(symbol: .rightPanel, color: palette.parts.inspectorTabIcon)
            }
            .accessibilityLabel(Text("Hide Right Panel"))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Panel"))
    }

    private func tab(_ part: SidePanelPart) -> some View {
        let active = palette.activeInspectorTab
        return IconStripTab(
            symbol: part.symbol, title: part.title, isSelected: panel.part == part,
            color: palette.parts.inspectorTabIcon, active: (active.icon, active.tile)
        ) { panel.show(part) }
    }
}

/// The content of the panel on its color. The texts and controls of the system follow: their levels (`.secondary`) are
/// the colors of the palette and their color scheme is the one that reads on the panel.
private struct ColoredPanel: ViewModifier {
    let palette: ThemePalette
    let page: ThemePalette

    func body(content: Content) -> some View {
        content
            .foregroundStyle(palette.text, palette.muted, palette.muted)
            .tint(palette.accent)
            .environment(\.stateColors, palette.readableStateColors)
            .environment(\.themePalette, palette)
            .environment(\.isOnColoredPanel, true)
            .environment(\.colorScheme, palette.contentColorScheme)
            .background(palette.fill(of: .inspector, inside: page).style, ignoresSafeAreaEdges: [.horizontal, .bottom])
            // The clock and the battery have one color over the whole window, the one for the bar.
            .background(page.scoped(to: .toolbar).chrome, ignoresSafeAreaEdges: .top)
    }
}

/// A dialog opened from the colored panel is not on it.
private struct DialogOfColoredPanel: ViewModifier {
    @Environment(\.isOnColoredPanel) private var isOnColoredPanel
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        if isOnColoredPanel {
            let dialog = palette.onDialog()
            content
                .foregroundStyle(Color.primary, Color.secondary, Color(.tertiaryLabel))
                .tint(dialog.accent)
                .environment(\.themePalette, dialog)
                .environment(\.isOnColoredPanel, false)
                .environment(\.colorScheme, dialog.colorScheme)
        } else {
            content
        }
    }
}

private struct ClearPageOnColoredPanel: ViewModifier {
    @Environment(\.isOnColoredPanel) private var isOnColoredPanel

    func body(content: Content) -> some View {
        if isOnColoredPanel {
            content.containerBackground(.clear, for: .navigation)
        } else {
            content
        }
    }
}

extension View {
    func coloredPanel(_ palette: ThemePalette, page: ThemePalette) -> some View {
        modifier(ColoredPanel(palette: palette, page: page))
    }

    /// On the content of a sheet or a popover that a view of the panel presents.
    func dialogOfColoredPanel() -> some View { modifier(DialogOfColoredPanel()) }

    /// On the first page of a navigation stack in the panel.
    func clearPageOnColoredPanel() -> some View { modifier(ClearPageOnColoredPanel()) }
}
