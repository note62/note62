import AppKit
import IconKit
import SharedUI
import SwiftUI
import ThemeKit

// MARK: - Parts of the page

/// A section of the page: a small heading in capitals in the muted color, under it a box with rounded corners and a
/// fine border in the colors of the theme; the rows inside are divided by `SettingsBoxDivider`.
struct SettingsBox<Content: View>: View {
    @Environment(\.chrome) private var chrome
    private let title: Text
    private let content: Content

    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = Text(title)
        self.content = content()
    }

    init(verbatim title: String, @ViewBuilder content: () -> Content) {
        self.title = Text(verbatim: title)
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            title
                .textCase(.uppercase)
                .font(chrome.font(11, .semibold))
                .foregroundStyle(chrome.muted)
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(shape.fill(chrome.chrome))
                .overlay(shape.strokeBorder(chrome.border, lineWidth: 1))
        }
    }
}

struct SettingsBoxDivider: View {
    @Environment(\.chrome) private var chrome

    var body: some View {
        Rectangle().fill(chrome.border).frame(height: 1).padding(.leading, 14)
    }
}

/// A row of a box: the name in bold and the description in the muted color on the left, the control on the right.
struct SettingsRow<Control: View>: View {
    @Environment(\.chrome) private var chrome
    let title: LocalizedStringKey
    let hint: LocalizedStringKey?
    let control: Control

    init(_ title: LocalizedStringKey, hint: LocalizedStringKey? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.hint = hint
        self.control = control()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(chrome.font(13, .semibold)).foregroundStyle(chrome.text)
                if let hint {
                    Text(hint)
                        .font(chrome.font(11))
                        .foregroundStyle(chrome.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

/// A card of a choice (docs/09, "Karta výběru"): a small preview in a frame with rounded corners and the name under
/// it. The selected card has a frame in the accent color and its name in bold. A `Button` with `.plain`, so it works
/// with the keyboard and VoiceOver; the card draws itself from the theme.
struct SelectionCard<Preview: View>: View {
    @Environment(\.chrome) private var chrome
    let title: Text?
    let isSelected: Bool
    var dashed = false
    var previewHeight: CGFloat = 64
    /// The width of the whole card; nil = as wide as the container gives (#950: the grids use a fixed width).
    var width: CGFloat?
    let action: () -> Void
    @ViewBuilder let preview: () -> Preview

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Button(action: action) {
            VStack(spacing: 6) {
                preview()
                    .frame(maxWidth: .infinity)
                    .frame(height: previewHeight)
                    .clipShape(shape)
                    .padding(3)
                    .overlay(
                        shape.inset(by: -0.5)
                            .stroke(
                                isSelected ? chrome.accent : chrome.border,
                                style: StrokeStyle(lineWidth: isSelected ? 2 : 1, dash: dashed ? [4, 3] : [])))
                if let title {
                    title
                        .font(chrome.font(12, isSelected ? .semibold : .regular))
                        .foregroundStyle(chrome.text)
                        .lineLimit(1)
                }
            }
            .frame(width: width)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The cards of a choice have a fixed size and the grid wraps them to as many columns as fit the width (#950); a
/// wider window adds columns instead of stretching the cards. The cards line up at the leading edge.
enum SelectionCardGrid {
    /// A theme or mode card: 190 pt wide, the preview 16:10 (inside the frame of 3 pt around it).
    static let theme = Size(width: 190, previewHeight: 115)
    /// A Dock icon card.
    static let dockIcon = Size(width: 104, previewHeight: 80)
    /// A menu bar icon card.
    static let menuBarIcon = Size(width: 76, previewHeight: 44)

    struct Size {
        let width: CGFloat
        let previewHeight: CGFloat
    }

    static func columns(_ size: Size, spacing: CGFloat) -> [GridItem] {
        [GridItem(.adaptive(minimum: size.width, maximum: size.width), spacing: spacing, alignment: .top)]
    }
}

/// A small window in the colors of a theme: the bar of icons, the sidebar and the page with a few lines of text. With
/// `right`, the right half shows the other appearance.
struct WindowPreview: View {
    let left: ThemePreviewColors
    var right: ThemePreviewColors?

    var body: some View {
        ZStack {
            Window(colors: left)
            if let right {
                Window(colors: right)
                    .mask(alignment: .trailing) {
                        GeometryReader { proxy in
                            Rectangle().frame(width: proxy.size.width / 2).frame(
                                maxWidth: .infinity, alignment: .trailing)
                        }
                    }
            }
        }
        .accessibilityHidden(true)
    }

    private struct Window: View {
        let colors: ThemePreviewColors

        var body: some View {
            GeometryReader { proxy in
                let width = proxy.size.width
                HStack(spacing: 0) {
                    VStack(spacing: 4) {
                        ForEach(0..<3, id: \.self) { index in
                            Circle().fill(index == 0 ? colors.accent.color : colors.muted.color.opacity(0.6))
                                .frame(width: 4, height: 4)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 6)
                    .frame(width: max(width * 0.08, 8))
                    .frame(maxHeight: .infinity)
                    .background(colors.rail.color)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(0..<4, id: \.self) { index in
                            Capsule().fill(colors.muted.color.opacity(0.5))
                                .frame(width: width * (index.isMultiple(of: 2) ? 0.14 : 0.1), height: 2)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(6)
                    .frame(width: width * 0.24, alignment: .leading)
                    .frame(maxHeight: .infinity)
                    .background(colors.sidebar.color)
                    VStack(alignment: .leading, spacing: 4) {
                        Capsule().fill(colors.text.color).frame(width: width * 0.3, height: 3)
                        Capsule().fill(colors.accent.color).frame(width: width * 0.18, height: 2)
                        ForEach(0..<3, id: \.self) { index in
                            Capsule().fill(colors.muted.color)
                                .frame(width: width * (index == 2 ? 0.25 : 0.45), height: 2)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(colors.background.color)
                }
            }
        }
    }
}

/// The row of accent colors: the accent of the theme, the presets and a circle that opens the color panel for any
/// color. The selected circle has a ring.
struct AccentColorRow: View {
    @Environment(\.chrome) private var chrome
    @Environment(AppearanceModel.self) private var appearance
    let active: ActiveTheme

    private var themeAccent: RGBA {
        ActiveTheme(theme: active.theme, appearance: active.appearance, accent: nil, options: [:]).effectiveAccent
    }

    var body: some View {
        let choice = appearance.accentChoice
        HStack(spacing: 8) {
            circle(themeAccent.color, label: "Theme Accent", isSelected: choice == .theme) {
                appearance.setAccent(nil)
            }
            ForEach(AccentPreset.allCases) { preset in
                circle(preset.color.color, label: preset.title, isSelected: choice == .preset(preset)) {
                    appearance.setAccent(preset.color)
                }
            }
            customCircle(choice: choice)
        }
    }

    private func circle(
        _ fill: Color, label: LocalizedStringKey, isSelected: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) { Swatch(fill: AnyShapeStyle(fill), isSelected: isSelected) }
            .buttonStyle(.plain)
            .help(Text(label))
            .accessibilityLabel(Text(label))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func customCircle(choice: AccentChoice) -> some View {
        let custom: RGBA? = if case .custom(let color) = choice { color } else { nil }
        let fill =
            custom.map { AnyShapeStyle($0.color) }
            ?? AnyShapeStyle(
                AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center))
        return Button {
            AccentColorPanel.shared.show(color: active.effectiveAccent) { appearance.setAccent($0) }
        } label: {
            Swatch(fill: fill, isSelected: custom != nil)
        }
        .buttonStyle(.plain)
        .help(Text("Custom Color…"))
        .accessibilityLabel(Text("Custom Color…"))
        .accessibilityAddTraits(custom != nil ? .isSelected : [])
    }

    private struct Swatch: View {
        @Environment(\.chrome) private var chrome
        let fill: AnyShapeStyle
        let isSelected: Bool

        var body: some View {
            Circle().fill(fill)
                .frame(width: 16, height: 16)
                .padding(3)
                .overlay(Circle().strokeBorder(isSelected ? chrome.text.opacity(0.7) : .clear, lineWidth: 2))
                .contentShape(Circle())
        }
    }
}

extension AccentPreset {
    var title: LocalizedStringKey {
        switch self {
        case .blue: "Blue"
        case .purple: "Purple"
        case .pink: "Pink"
        case .red: "Red"
        case .orange: "Orange"
        case .green: "Green"
        case .graphite: "Graphite"
        }
    }
}

/// The system color panel for an accent of the user's own: it reports every change of the color.
@MainActor
final class AccentColorPanel: NSObject {
    static let shared = AccentColorPanel()
    private var onChange: ((RGBA) -> Void)?

    func show(color: RGBA, onChange: @escaping (RGBA) -> Void) {
        let panel = NSColorPanel.shared
        self.onChange = nil
        panel.showsAlpha = false
        panel.color = NSColor(color.color)
        self.onChange = onChange
        panel.setTarget(self)
        panel.setAction(#selector(colorChanged(_:)))
        panel.orderFront(nil)
    }

    @objc private func colorChanged(_ sender: NSColorPanel) {
        guard let color = sender.color.usingColorSpace(.sRGB) else { return }
        onChange?(
            RGBA(
                red: Double(color.redComponent), green: Double(color.greenComponent),
                blue: Double(color.blueComponent)))
    }
}
