import SharedUI
import SwiftUI
import ThemeKit

/// A row of the lists of the design (docs/09): 8 pt corners, the accent color on the selected one.
struct SelectableRow: View {
    let selected: Bool
    let select: () -> Void
    let title: Text
    let icon: AppIcon
    var count: Int?
    var depth = 0
    /// Folders with subfolders: whether they are open and how to toggle them.
    var disclosure: (isExpanded: Bool, toggle: () -> Void)?
    /// The marks of a folder of the tree, after its name.
    var marks: FolderMarks?
    /// The settings "Bold Folders" and "Dimmed Folders" (the tree only).
    var bold = false
    var dimmed = false
    /// A row of the tree of notes: as dense as `TreeRowMetrics`; the rows of other lists are 44 pt high.
    var isTree = false
    /// A count of 0 is shown (the views of tasks), not left out.
    var showsZero = false
    /// Whether the icon leaves room for the arrow of a folder; false in a list that has no folders.
    var hasArrowColumn = true
    @Environment(\.themePalette) private var palette
    @ScaledMetric(relativeTo: .body) private var treeHeight = TreeRowMetrics.height

    private var height: CGFloat { isTree ? treeHeight : 44 }

    var body: some View {
        HStack(spacing: 4) {
            // The level and the inset of the row belong to the arrow, which is then as wide as they allow.
            chevron
            HStack(spacing: 8) {
                AppIconView(icon)
                    .foregroundStyle(selected ? palette.accentText : palette.dimColor(dimmed) ?? palette.muted)
                    .iconColumn()
                title
                    .fontWeight(selected || bold ? .semibold : .regular)
                    .lineLimitForTextSize()
                marks
                Spacer(minLength: 4)
                if let count = RowCount.shown(count, showsZero: showsZero) {
                    Text(count, format: .number)
                        .font(.footnote)
                        .foregroundStyle(palette.rowMuted(isSelected: selected))
                }
            }
            .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
            .padding(.trailing, TreeRowMetrics.inset)
            .contentShape(Rectangle())
            .onTapGesture(perform: select)
            .accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
        .foregroundStyle(selected ? palette.accentText : palette.dimColor(dimmed) ?? palette.text)
        .opacity(palette.dimOpacity(dimmed))
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(RowBackground(selected: selected))
    }

    private var lead: CGFloat { TreeRowMetrics.inset + CGFloat(depth) * 16 }

    @ViewBuilder private var chevron: some View {
        if let disclosure {
            Button(action: disclosure.toggle) {
                HStack(spacing: 0) {
                    Color.clear.frame(width: lead, height: 1)
                    AppIconView(.chevronRight, size: 14.5)
                        .rotationEffect(.degrees(disclosure.isExpanded ? 90 : 0))
                        .foregroundStyle(palette.faint)
                        .iconColumn(28, icon: 14.5)
                }
                .frame(minHeight: height)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(disclosure.isExpanded ? Text("Collapse") : Text("Expand"))
        } else if !hasArrowColumn {
            // The spacing of the row is between it and the icon.
            Color.clear.frame(width: lead - 4, height: 1)
        } else {
            HStack(spacing: 0) {
                Color.clear.frame(width: lead, height: 1)
                Color.clear.frame(height: 1).iconColumn(28, icon: 14.5)
            }
        }
    }
}

/// The measures of the rows of the tree of notes (docs/09): about 8 pt between two lines of text, 32 pt at the
/// default text size, growing with it.
enum TreeRowMetrics {
    static let height: CGFloat = 32
    static let inset: CGFloat = 14
}

extension ThemePalette {
    /// The color of a dimmed row of the tree when the theme sets one (`tree.dimFolder`).
    func dimColor(_ dimmed: Bool) -> Color? { dimmed ? parts.treeDimFolder : nil }

    /// Without a color of its own, a dimmed row fades.
    func dimOpacity(_ dimmed: Bool) -> Double { dimmed && parts.treeDimFolder == nil ? 0.55 : 1 }
}

/// The background of a row of a list: the soft accent color when selected.
struct RowBackground: View {
    let selected: Bool
    @Environment(\.themePalette) private var palette

    var body: some View {
        RowTile(isSelected: selected, palette: palette, radius: 8)
            .padding(.horizontal, 6)
            .padding(.vertical, palette.style.selection == .full ? 0 : 1)
    }
}

/// The title of a group in a list: small capitals, muted (docs/09).
struct SectionTitle: View {
    let text: LocalizedStringKey
    @Environment(\.themePalette) private var palette

    init(_ text: LocalizedStringKey) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .textCase(.uppercase)
            .tracking(0.6)
            .foregroundStyle(palette.sectionHeading)
    }
}

/// The style of the buttons of the app (`AppButtonStyle`) with a touch target as large as a finger: the style is 24 pt
/// high, the pressed area and the highlight are the 44 pt around it.
struct TouchButtonStyle: ButtonStyle {
    let base: AppButtonStyle

    func makeBody(configuration: Configuration) -> some View {
        base.makeBody(configuration: configuration)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}

/// A button of the dialogs in the one style of the app (docs/09).
struct ActionButton: View {
    let title: LocalizedStringKey
    var kind: AppButtonStyle.Kind = .secondary
    let action: () -> Void
    @Environment(\.themePalette) private var palette
    @Environment(\.buttonsOnCard) private var onCard

    var body: some View {
        Button(action: action) { Text(title) }
            .buttonStyle(TouchButtonStyle(base: AppButtonStyle(kind, colors: colors)))
    }

    private var colors: AppButtonColors {
        var colors = AppButtonColors(palette)
        // The card of a form has about the color of the border of the theme.
        if onCard { colors.border = palette.muted.opacity(0.55) }
        return colors
    }
}

extension EnvironmentValues {
    /// Set on the sheets of forms: their buttons sit on cards.
    @Entry var buttonsOnCard = false
}

extension View {
    /// The prominent button of the system in the prominent color of the theme, or in its accent when it sets none.
    func prominentButton() -> some View { modifier(ProminentButton()) }

    /// A round icon of the main action (Send) on the prominent color of the theme, or just the icon when it sets none.
    func prominentIcon(_ isProminent: Bool) -> some View { modifier(ProminentIcon(isProminent: isProminent)) }
}

private struct ProminentButton: ViewModifier {
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        if let prominent = palette.prominent {
            content.buttonStyle(.borderedProminent).tint(prominent.fill).foregroundStyle(prominent.label)
        } else {
            content.buttonStyle(.borderedProminent)
        }
    }
}

private struct ProminentIcon: ViewModifier {
    let isProminent: Bool
    @Environment(\.themePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        if isProminent, let prominent = palette.prominent {
            content
                .foregroundStyle(prominent.label)
                .background(prominent.fill, in: Circle())
                .opacity(isEnabled ? 1 : 0.4)
        } else {
            content
        }
    }
}
