import SharedUI
import SwiftUI
import ThemeKit

/// Settings › Appearance (docs/09), the choices and texts of the Mac: light, dark or as the system, High Contrast,
/// the theme (cards, one for both modes, or one for each), the note background, the size of the text and the accent,
/// then the options of the theme. A choice applies at once.
struct AppearanceSettingsPage: View {
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage(EditorPreferences.textSizeKey) private var textSize = TextSize.default
    /// The choice of a theme for each mode; open at first when the stored themes differ.
    @State private var separateThemes: Bool?
    @AppStorage(RibbonLabels.storageKey) private var showsRailLabels = RibbonLabels.shownByDefault

    private var active: ActiveTheme { appearance.active(colorScheme, contrast) }
    private var isSeparate: Bool { separateThemes ?? appearance.usesSeparateThemes }

    // The setters of the bindings are closures, not method references: Swift 6.3 crashed in IR generation on the
    // reabstraction thunk of a method passed as the setter (iOS build).
    var body: some View {
        CardForm {
            modeSection
            // Only the iPhone has the bottom bar to choose, only the iPad the rail.
            Section {
                if UIDevice.current.userInterfaceIdiom == .phone {
                    NavigationLink {
                        BottomBarSettingsPage().flatBack()
                    } label: {
                        Text("Bottom Bar")
                    }
                } else {
                    Toggle(RibbonLabels.title, isOn: $showsRailLabels)
                }
            }
            ThemeSection(isSeparate: isSeparate) { separateThemes = false }
            separateSection
            noteSection
            AppIconSection()
            sidebarFoldersSection
            ThemeOptionsSection(theme: active.theme)
            Section {
                ActionButton(title: "Reset Appearance") {
                    appearance.resetAll()
                    textSize = TextSize.default
                    separateThemes = false
                }
            }
        }
        .settingsPage("Appearance")
        .onAppear { if separateThemes == nil { separateThemes = appearance.usesSeparateThemes } }
        .onChange(of: appearance.usesSeparateThemes) { _, separate in if separate { separateThemes = true } }
    }

    private var modeSection: some View {
        Section {
            Picker("Mode", selection: Binding(get: { appearance.settings.mode }, set: { appearance.setMode($0) })) {
                ForEach(AppearanceMode.allCases) { mode in Text(mode.title).tag(mode) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Toggle(
                "High Contrast",
                isOn: Binding(
                    get: { appearance.settings.highContrastAutomatic },
                    set: { appearance.setHighContrastAutomatic($0) }))
        } header: {
            Text("Mode")
        } footer: {
            Text("Use High Contrast when the system asks for more contrast")
        }
    }

    private var separateSection: some View {
        Section {
            Toggle(
                "Different Themes for Light and Dark Mode",
                isOn: Binding(
                    get: { isSeparate },
                    set: { open in
                        separateThemes = open
                        if !open { appearance.useOneTheme(from: active.appearance) }
                    }))
            if isSeparate {
                themePicker("Light Theme", .light)
                themePicker("Dark Theme", .dark)
            }
        } footer: {
            Text("Different themes hint")
        }
    }

    private func themePicker(_ title: LocalizedStringKey, _ kind: Appearance) -> some View {
        Picker(
            title,
            selection: Binding(
                get: { appearance.selectedTheme(for: kind).id },
                set: { appearance.select(theme: $0, for: kind) })
        ) {
            ForEach(appearance.themes(for: kind), id: \.id) { theme in
                Text(verbatim: theme.localizedName()).tag(theme.id)
            }
        }
    }

    /// How the folders look in the tree: the same for every theme.
    private var sidebarFoldersSection: some View {
        Section {
            Toggle(
                "Bold Folders",
                isOn: Binding(get: { appearance.settings.boldFolders }, set: { appearance.setBoldFolders($0) }))
            VStack(alignment: .leading) {
                Text("Dimmed Folders")
                FolderListField(label: String(localized: "Dimmed Folders"), stored: appearance.settings.dimFolders) {
                    appearance.setDimFolders($0)
                }
            }
            Toggle(
                "Dim the Archive",
                isOn: Binding(get: { appearance.settings.dimsArchive }, set: { appearance.setDimsArchive($0) }))
        } header: {
            Text("Sidebar Folders")
        } footer: {
            Text("Dimmed folders hint")
        }
    }

    private var noteSection: some View {
        Section {
            Picker(
                "Note Background",
                selection: Binding(get: { appearance.settings.noteSurface }, set: { appearance.setNoteSurface($0) })
            ) {
                ForEach(NoteSurface.allCases) { surface in Text(surface.title).tag(surface) }
            }
            VStack(alignment: .leading) {
                Text("Text Size")
                HStack {
                    Text(verbatim: "A").font(.caption).accessibilityHidden(true)
                    Slider(
                        value: Binding(get: { TextSize.clamped(textSize) }, set: { textSize = $0 }),
                        in: TextSize.range, step: 1
                    ) {
                        Text("Text Size")
                    }
                    Text(verbatim: "A").font(.title3).accessibilityHidden(true)
                }
            }
            AccentColorRow(active: active)
        } header: {
            Text("Note")
        } footer: {
            Text("Note section touch hint")
        }
    }
}

/// The row of accent colors: the accent of the theme, the presets and the system color picker for any color.
private struct AccentColorRow: View {
    let active: ActiveTheme
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.themePalette) private var palette
    @ScaledMetric private var size: CGFloat = 24

    private var themeAccent: RGBA {
        ActiveTheme(theme: active.theme, appearance: active.appearance, accent: nil, options: [:]).effectiveAccent
    }

    var body: some View {
        VStack(alignment: .leading) {
            Text("Accent Color")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: max(size + 16, 44)))], alignment: .leading) {
                circle(themeAccent, label: "Theme Accent", choice: .theme, accent: nil)
                ForEach(AccentPreset.allCases) { preset in
                    circle(preset.color, label: preset.title, choice: .preset(preset), accent: preset.color)
                }
            }
            ColorPicker(
                "Custom Color…",
                selection: Binding(
                    get: { active.effectiveAccent.color },
                    set: { if let color = $0.rgba { appearance.setAccent(color) } }),
                supportsOpacity: false)
        }
    }

    private func circle(_ fill: RGBA, label: LocalizedStringKey, choice: AccentChoice, accent: RGBA?) -> some View {
        let isSelected = appearance.accentChoice == choice
        return Button {
            appearance.setAccent(accent)
        } label: {
            Circle().fill(fill.color)
                .frame(width: size, height: size)
                .padding(4)
                .overlay(Circle().strokeBorder(isSelected ? palette.text : .clear, lineWidth: 2))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension AppearanceModel {
    /// The model of the app, with the themes of this device.
    @MainActor static func forDevice() -> AppearanceModel {
        let model = AppearanceModel(store: UserDefaultsAppearanceStore())
        model.reloadUserThemes(applicationSupport: deviceThemesFolder)
        return model
    }
}
