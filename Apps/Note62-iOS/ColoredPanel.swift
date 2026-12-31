import SharedUI
import SwiftUI
import ThemeKit

// The panel beside the note in the colors `inspector.*` of a theme (docs/09, docs/14). Without them nothing here is
// used and the panel keeps the colors of the page.

extension EnvironmentValues {
    /// The view lies on the colored panel: what paints a background of the system elsewhere lets the panel through.
    @Entry var isOnColoredPanel = false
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
                icon(.rightPanel, color: palette.parts.inspectorTabIcon)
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
        let isSelected = panel.part == part
        let active = palette.activeInspectorTab
        return Button {
            panel.show(part)
        } label: {
            icon(part.symbol, color: isSelected ? active.icon : palette.parts.inspectorTabIcon)
                .background { if isSelected { palette.rect(8).fill(active.tile) } }
        }
        .accessibilityLabel(Text(part.title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func icon(_ symbol: AppIcon, color: Color) -> some View {
        AppIconView(symbol)
            .foregroundStyle(color)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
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

private struct ClearRowOnColoredPanel: ViewModifier {
    @Environment(\.isOnColoredPanel) private var isOnColoredPanel

    func body(content: Content) -> some View {
        content.listRowBackground(isOnColoredPanel ? Color.clear : nil)
    }
}

private struct ClearFormOnColoredPanel: ViewModifier {
    @Environment(\.isOnColoredPanel) private var isOnColoredPanel

    func body(content: Content) -> some View {
        if isOnColoredPanel { content.scrollContentBackground(.hidden) } else { content }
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

    /// On the rows of a form in the panel.
    func clearRowOnColoredPanel() -> some View { modifier(ClearRowOnColoredPanel()) }

    /// On a form in the panel.
    func clearFormOnColoredPanel() -> some View { modifier(ClearFormOnColoredPanel()) }
}
