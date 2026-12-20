import AppKit
import IconKit
import SharedUI
import SwiftUI
import ThemeKit
import UniformTypeIdentifiers

/// The Appearance pane (#928): sections with a small heading and a framed box, the mode and the theme as cards with a
/// small window, the note background, the text size and the accent color as rows (docs/09, "Vzhled").
struct AppearanceSettingsView: View {
    @Environment(\.chrome) private var chrome
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage(EditorSetting.fontSizeKey) private var fontSize = TextSize.default
    @State private var importer = ThemeImportModel()
    @State private var isImporting = false
    @State private var themeToRemove: Theme?
    /// The advanced choice of a theme for each mode; open at first when the stored themes differ.
    @State private var separateThemes: Bool?

    private var active: ActiveTheme { appearance.active(colorScheme, contrast) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Appearance")
                    .font(chrome.font(22, .bold))
                    .foregroundStyle(chrome.text)
                    .accessibilityAddTraits(.isHeader)
                modeSection
                themeSection
                noteSection
                sidebarFoldersSection
                optionsSection(for: active.theme)
                HStack {
                    Spacer()
                    Button("Reset Appearance") {
                        appearance.resetAll()
                        separateThemes = false
                    }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .scrollContentBackground(.hidden)
        .background(chrome.background)
        .toggleStyle(.switch)
        .themeImportDialogs(importer)
        .onAppear { if separateThemes == nil { separateThemes = appearance.usesSeparateThemes } }
        // Different themes chosen elsewhere (the command palette, "Use Now" after an import) open the advanced choice.
        .onChange(of: appearance.usesSeparateThemes) { _, separate in if separate { separateThemes = true } }
    }

    // MARK: Mode

    private var modeSection: some View {
        SettingsBox("Mode") {
            HStack(alignment: .top, spacing: 14) {
                ForEach(AppearanceMode.allCases) { mode in
                    SelectionCard(title: Text(mode.title), isSelected: appearance.settings.mode == mode) {
                        appearance.setMode(mode)
                    } preview: {
                        modePreview(mode)
                    }
                }
            }
            .padding(14)
            SettingsBoxDivider()
            SettingsRow(
                "High Contrast", hint: "Use High Contrast when the system asks for more contrast"
            ) {
                Toggle(
                    "High Contrast",
                    isOn: Binding(
                        get: { appearance.settings.highContrastAutomatic },
                        set: { appearance.setHighContrastAutomatic($0) })
                )
                .labelsHidden()
            }
        }
    }

    @ViewBuilder private func modePreview(_ mode: AppearanceMode) -> some View {
        let light = ThemePreviewColors(theme: appearance.selectedTheme(for: .light), appearance: .light)
        let dark = ThemePreviewColors(theme: appearance.selectedTheme(for: .dark), appearance: .dark)
        switch mode {
        case .system: WindowPreview(left: light, right: dark)
        case .light: WindowPreview(left: light)
        case .dark: WindowPreview(left: dark)
        }
    }

    // MARK: Theme

    private var themeSection: some View {
        SettingsBox("Theme") {
            VStack(alignment: .leading, spacing: 12) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 4), spacing: 14) {
                    ForEach(appearance.themes, id: \.id) { theme in
                        themeCard(theme)
                    }
                    SelectionCard(title: Text("Import Theme…"), isSelected: false, dashed: true) {
                        isImporting = true
                    } preview: {
                        AppIconView(.add, size: 18)
                            .foregroundStyle(chrome.muted)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                Text("Theme grid hint")
                    .font(chrome.font(11))
                    .foregroundStyle(chrome.muted)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(appearance.problems) { problem in
                    ThemeProblemRow(problem: problem)
                }
                if !appearance.problems.isEmpty {
                    Button("Reload Themes") { appearance.reloadUserThemes() }
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                }
            }
            .padding(14)
            SettingsBoxDivider()
            SettingsRow("Different Themes for Light and Dark Mode", hint: "Different themes hint") {
                Toggle(
                    "Different Themes for Light and Dark Mode",
                    isOn: Binding(
                        get: { separateThemes ?? appearance.usesSeparateThemes },
                        set: { open in
                            separateThemes = open
                            if !open { appearance.useOneTheme(from: active.appearance) }
                        })
                )
                .labelsHidden()
            }
            if separateThemes ?? appearance.usesSeparateThemes {
                SettingsBoxDivider()
                SettingsRow("Light Theme") { themePopup(for: .light) }
                SettingsBoxDivider()
                SettingsRow("Dark Theme") { themePopup(for: .dark) }
            }
        }
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: [UTType(filenameExtension: ThemePackage.fileExtension) ?? .data]
        ) { result in
            guard case .success(let file) = result else { return }
            let scoped = file.startAccessingSecurityScopedResource()
            defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            importer.begin(file: file, appearance: appearance)
        }
        .alert(
            themeToRemove.map { String(localized: "Remove the theme “\($0.name)”?") } ?? "",
            isPresented: Binding(get: { themeToRemove != nil }, set: { if !$0 { themeToRemove = nil } }),
            presenting: themeToRemove
        ) { theme in
            Button("Remove", role: .destructive) { appearance.removeTheme(id: theme.id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The theme is deleted from this Mac. If it is in use, the default theme takes its place.")
        }
    }

    private func themeCard(_ theme: Theme) -> some View {
        SelectionCard(
            title: Text(verbatim: theme.localizedName()),
            isSelected: !(separateThemes ?? false) && appearance.sharedThemeID == theme.id
        ) {
            appearance.selectForBothModes(theme: theme.id)
            separateThemes = false
        } preview: {
            WindowPreview(
                left: ThemePreviewColors(theme: theme, appearance: .light),
                right: ThemePreviewColors(theme: theme, appearance: .dark))
        }
        .contextMenu {
            if appearance.canRemoveTheme(id: theme.id) {
                Button("Remove…", role: .destructive) { themeToRemove = theme }
            }
        }
    }

    private func themePopup(for appearanceKind: Appearance) -> some View {
        AppPopup(
            options: appearance.themes(for: appearanceKind).map { ($0.id, Text(verbatim: $0.localizedName())) },
            selection: Binding(
                get: { appearance.selectedTheme(for: appearanceKind).id },
                set: { appearance.select(theme: $0, for: appearanceKind) }))
    }

    // MARK: Note

    private var noteSection: some View {
        SettingsBox("Note") {
            SettingsRow(
                "Note Background",
                hint: "The editor and the preview can be light in a dark app and the other way round."
            ) {
                AppSegmentedControl(
                    options: NoteSurface.allCases.map { ($0, Text($0.title)) },
                    selection: Binding(
                        get: { appearance.settings.noteSurface }, set: { appearance.setNoteSurface($0) }))
            }
            SettingsBoxDivider()
            SettingsRow("Text Size", hint: "Text size row hint") {
                HStack(spacing: 8) {
                    Text(verbatim: "A").font(.system(size: 11)).accessibilityHidden(true)
                    Slider(
                        value: Binding(get: { TextSize.clamped(fontSize) }, set: { fontSize = $0 }),
                        in: TextSize.range, step: 1
                    ) {
                        Text("Text Size")
                    }
                    .labelsHidden()
                    .frame(width: 160)
                    Text(verbatim: "A").font(.system(size: 18)).accessibilityHidden(true)
                }
                .foregroundStyle(chrome.muted)
            }
            SettingsBoxDivider()
            SettingsRow("Accent Color", hint: "Accent color hint") {
                AccentColorRow(active: active)
            }
        }
    }

    // MARK: Folders

    /// How the folders look in the sidebar: the same for every theme.
    private var sidebarFoldersSection: some View {
        SettingsBox("Sidebar Folders") {
            SettingsRow("Bold Folders") {
                Toggle(
                    "Bold Folders",
                    isOn: Binding(get: { appearance.settings.boldFolders }, set: { appearance.setBoldFolders($0) })
                )
                .labelsHidden()
            }
            SettingsBoxDivider()
            FoldersField(
                label: String(localized: "Dimmed Folders"), stored: appearance.settings.dimFolders,
                hint: String(localized: "Dimmed folders hint")
            ) { appearance.setDimFolders($0) }
            .padding(14)
        }
    }

    // MARK: Options

    @ViewBuilder private func optionsSection(for theme: Theme) -> some View {
        if !theme.options.isEmpty {
            SettingsBox(verbatim: String(localized: "Options of “\(theme.localizedName())”")) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(theme.options, id: \.id) { option in
                        OptionRow(option: option, theme: theme)
                            // the strength of the tint has no effect while the tint is off
                            .disabled(
                                option.id == "chromeAmount"
                                    && appearance.options(of: theme)["tintedChrome"]?.boolValue == false)
                    }
                    Button("Reset Options") { appearance.resetOptions(of: theme) }
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                }
                .padding(14)
            }
        }
    }
}

// MARK: - Parts of the page

/// A section of the page: a small heading in capitals in the muted color, under it a box with rounded corners and a
/// fine border in the colors of the theme; the rows inside are divided by `SettingsBoxDivider`.
private struct SettingsBox<Content: View>: View {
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

private struct SettingsBoxDivider: View {
    @Environment(\.chrome) private var chrome

    var body: some View {
        Rectangle().fill(chrome.border).frame(height: 1).padding(.leading, 14)
    }
}

/// A row of a box: the name in bold and the description in the muted color on the left, the control on the right.
private struct SettingsRow<Control: View>: View {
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
private struct SelectionCard<Preview: View>: View {
    @Environment(\.chrome) private var chrome
    let title: Text
    let isSelected: Bool
    var dashed = false
    let action: () -> Void
    @ViewBuilder let preview: () -> Preview

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Button(action: action) {
            VStack(spacing: 6) {
                preview()
                    .frame(maxWidth: .infinity)
                    .frame(height: 64)
                    .clipShape(shape)
                    .padding(3)
                    .overlay(
                        shape.inset(by: -0.5)
                            .stroke(
                                isSelected ? chrome.accent : chrome.border,
                                style: StrokeStyle(lineWidth: isSelected ? 2 : 1, dash: dashed ? [4, 3] : [])))
                title
                    .font(chrome.font(12, isSelected ? .semibold : .regular))
                    .foregroundStyle(chrome.text)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A small window in the colors of a theme: the bar of icons, the sidebar and the page with a few lines of text. With
/// `right`, the right half shows the other appearance.
private struct WindowPreview: View {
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
private struct AccentColorRow: View {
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
private final class AccentColorPanel: NSObject {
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
