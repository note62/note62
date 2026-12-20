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
    /// The icon in the menu bar (and the quick-note window it opens), moved here from General (#928).
    @AppStorage(CaptureDesk.iconEnabledKey) private var menuBarIconEnabled = CaptureDesk.iconEnabledByDefault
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
                SnippetsSection()
                dockIconSection
                menuBarIconSection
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
            LazyVGrid(
                columns: SelectionCardGrid.columns(SelectionCardGrid.theme, spacing: 14), alignment: .leading,
                spacing: 14
            ) {
                ForEach(AppearanceMode.allCases) { mode in
                    SelectionCard(
                        title: Text(mode.title), isSelected: appearance.settings.mode == mode,
                        previewHeight: SelectionCardGrid.theme.previewHeight, width: SelectionCardGrid.theme.width
                    ) {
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
                LazyVGrid(
                    columns: SelectionCardGrid.columns(SelectionCardGrid.theme, spacing: 14), alignment: .leading,
                    spacing: 14
                ) {
                    ForEach(appearance.themes, id: \.id) { theme in
                        themeCard(theme)
                    }
                    SelectionCard(
                        title: Text("Import Theme…"), isSelected: false, dashed: true,
                        previewHeight: SelectionCardGrid.theme.previewHeight, width: SelectionCardGrid.theme.width
                    ) {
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
            isSelected: !(separateThemes ?? false) && appearance.sharedThemeID == theme.id,
            previewHeight: SelectionCardGrid.theme.previewHeight, width: SelectionCardGrid.theme.width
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

// MARK: - Icons

extension AppearanceSettingsView {
    /// The icon the Dock shows while the app runs (#927): a card for every color and motif.
    var dockIconSection: some View {
        SettingsBox("Dock Icon") {
            VStack(alignment: .leading, spacing: 12) {
                LazyVGrid(
                    columns: SelectionCardGrid.columns(SelectionCardGrid.dockIcon, spacing: 12), alignment: .leading,
                    spacing: 12
                ) {
                    ForEach(DockIconStyle.gridOrder, id: \.self) { style in
                        let name = Text(style.color.title) + Text(verbatim: ", ") + Text(style.motif.title)
                        SelectionCard(
                            title: nil, isSelected: appearance.isSelected(dockIcon: style),
                            previewHeight: SelectionCardGrid.dockIcon.previewHeight,
                            width: SelectionCardGrid.dockIcon.width
                        ) {
                            appearance.setDockIcon(style)
                        } preview: {
                            Image(
                                style.previewImageName(
                                    mode: appearance.settings.mode, system: colorScheme == .dark ? .dark : .light)
                            )
                            .resizable()
                            .scaledToFit()
                            .padding(4)
                        }
                        .help(name)
                        .accessibilityLabel(name)
                    }
                }
                Text("Dock icon hint")
                    .font(chrome.font(11))
                    .foregroundStyle(chrome.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
        }
    }

    /// The icon in the menu bar (moved here from General) and its mark, a template image; the marks can be chosen
    /// only while the icon is shown.
    var menuBarIconSection: some View {
        SettingsBox("Menu Bar Icon") {
            SettingsRow(
                "Show Icon in the Menu Bar",
                hint: """
                    The icon opens a small window for quick notes (its note is chosen in Settings › Folders and Roles). \
                    While it is on, Note62 keeps running after the last window is closed.
                    """
            ) {
                Toggle("Show Icon in the Menu Bar", isOn: $menuBarIconEnabled).labelsHidden()
            }
            SettingsBoxDivider()
            LazyVGrid(
                columns: SelectionCardGrid.columns(SelectionCardGrid.menuBarIcon, spacing: 12), alignment: .leading,
                spacing: 12
            ) {
                ForEach(MenuBarIconStyle.gridOrder) { style in
                    SelectionCard(
                        title: nil,
                        isSelected: menuBarIconEnabled && appearance.isSelected(menuBarIcon: style),
                        previewHeight: SelectionCardGrid.menuBarIcon.previewHeight,
                        width: SelectionCardGrid.menuBarIcon.width
                    ) {
                        appearance.setMenuBarIcon(style)
                    } preview: {
                        Image(nsImage: MenuBarIcon.image(style))
                            .renderingMode(.template)
                            .foregroundStyle(chrome.text)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(chrome.background)
                    }
                    .help(Text(style.title))
                    .accessibilityLabel(Text(style.title))
                }
            }
            .padding(14)
            .disabled(!menuBarIconEnabled)
            .opacity(menuBarIconEnabled ? 1 : 0.5)
        }
    }
}

extension DockIconColor {
    var title: LocalizedStringKey {
        switch self {
        case .followMode: "Follow Mode"
        case .rose: "Rose"
        case .amber: "Amber"
        case .graphite: "Graphite Icon"
        case .midnight: "Midnight"
        case .emerald: "Emerald"
        case .violet: "Violet"
        }
    }
}

extension IconMotif {
    var title: LocalizedStringKey {
        switch self {
        case .circle: "Circle"
        case .heart: "Heart"
        case .digits: "Digits 62"
        }
    }
}

extension MenuBarIconStyle {
    var title: LocalizedStringKey {
        switch self {
        case .squareCircle: "Square with Circle"
        case .squareHeart: "Square with Heart"
        case .squareDigits: "Square with 62"
        case .circle: "Circle"
        case .heart: "Heart"
        case .digits: "Digits 62"
        }
    }
}
