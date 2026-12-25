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
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(spacing: 4) {
            Color.clear.frame(width: CGFloat(depth) * 16, height: 1)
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
                if let count, count > 0 {
                    Text(count, format: .number)
                        .font(.footnote)
                        .foregroundStyle(palette.muted)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: select)
            .accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
        .foregroundStyle(selected ? palette.accentText : palette.dimColor(dimmed) ?? palette.text)
        .opacity(palette.dimOpacity(dimmed))
        .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14))
        .listRowSeparator(.hidden)
        .listRowBackground(RowBackground(selected: selected))
    }

    @ViewBuilder private var chevron: some View {
        if let disclosure {
            Button(action: disclosure.toggle) {
                AppIconView(.chevronRight, size: 14.5)
                    .rotationEffect(.degrees(disclosure.isExpanded ? 90 : 0))
                    .foregroundStyle(palette.faint)
                    .iconColumn(28, icon: 14.5)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(disclosure.isExpanded ? Text("Collapse") : Text("Expand"))
        } else {
            Color.clear.frame(height: 1).iconColumn(28, icon: 14.5)
        }
    }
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
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(selected ? palette.accentSoft : Color.clear)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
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
            .foregroundStyle(palette.muted)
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

    var body: some View {
        Button(action: action) { Text(title) }
            .buttonStyle(TouchButtonStyle(base: AppButtonStyle(kind, palette: palette)))
    }
}
