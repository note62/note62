import AppKit
import SharedUI
import SwiftUI
import ThemeKit

/// The Settings window (⌘,): the General pane (language), the Appearance pane (docs/09, docs/14), the Editor pane (line numbers), the Synchronization pane (docs/06), the Tasks pane (notifications, docs/07) and the Agent pane.
struct SettingsView: View {
    @AppStorage(SettingsTab.storageKey) private var tab = SettingsTab.appearance
    @Environment(AppearanceModel.self) private var appearance
    @Environment(ActiveSync.self) private var activeSync
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var chrome: ChromePalette { ChromePalette(appearance.active(colorScheme, contrast)) }

    private struct TabItem {
        let id: String
        let title: LocalizedStringKey
        let symbol: AppIcon
    }

    /// Wide enough for the row of tabs in every language of the app.
    static let width: CGFloat = 830
    static let minHeight: CGFloat = 420
    static let defaultHeight: CGFloat = 760

    private static let tabs = [
        TabItem(id: SettingsTab.general, title: "General", symbol: .settings),
        TabItem(id: SettingsTab.appearance, title: "Appearance", symbol: .palette),
        TabItem(id: SettingsTab.editor, title: "Editor", symbol: .alignLeft),
        TabItem(id: SettingsTab.vault, title: "Vault", symbol: .folder),
        TabItem(id: SettingsTab.security, title: "Security", symbol: .lock),
        TabItem(id: SettingsTab.sync, title: "Synchronization", symbol: .sync),
        TabItem(id: SettingsTab.tasks, title: "Tasks", symbol: .tasks),
        TabItem(id: SettingsTab.agent, title: "Agent", symbol: .agent),
        TabItem(id: SettingsTab.diagnostics, title: "Diagnostics", symbol: .tools),
    ]

    /// The tabs are a row of the buttons of the app on a solid bar (no system toolbar, which is translucent).
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(Self.tabs, id: \.id) { item in
                    Button {
                        tab = item.id
                    } label: {
                        VStack(spacing: 3) {
                            AppIconView(item.symbol, size: 17.5).frame(height: 20)
                            Text(item.title).lineLimit(1).fixedSize()
                        }
                        // As wide as its title: equal widths cut the long ones (“Synchronization”).
                        .frame(minWidth: 56)
                        // Room around the title, so that the tint of the selected tab does not end at the text.
                        .padding(.horizontal, 14)
                    }
                    .buttonStyle(SettingsTabStyle(isSelected: tab == item.id, colors: AppButtonColors(chrome)))
                    .accessibilityAddTraits(tab == item.id ? .isSelected : [])
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(chrome.chrome)
            .overlay(alignment: .bottom) { chrome.hairline.frame(height: 1) }
            vaultBanner
            pane
        }
        .background(chrome.background)
        .environment(\.chrome, chrome)
        // The width is fixed, the height is the user's: long panes (roles of folders, agents) need the room.
        .frame(width: Self.width)
        .frame(minHeight: Self.minHeight, idealHeight: Self.defaultHeight, maxHeight: .infinity)
        .background(
            SettingsWindowSizing(
                width: Self.width, minHeight: Self.minHeight, title: String(localized: "Settings"))
        )
        .preferredColorScheme(appearance.preferredColorScheme)
        .tint(appearance.active(colorScheme, contrast).tint)
        #if DEBUG
        // Debug builds: `-N62SettingsTab agent` opens that pane (screenshots).
        .onAppear {
            if let name = UserDefaults.standard.string(forKey: "N62SettingsTab") { tab = name }
        }
        #endif
    }

    /// The panes that belong to a vault say which one it is: the vault of the window the user was in last.
    @ViewBuilder private var vaultBanner: some View {
        if Self.vaultTabs.contains(tab), let vault = activeSync.service?.vault {
            Label {
                Text("These settings apply to the vault “\(vault.name)”.")
            } icon: {
                AppIconView(.folder)
            }
            .font(.callout)
            .foregroundStyle(chrome.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(chrome.chrome)
            .overlay(alignment: .bottom) { chrome.hairline.frame(height: 1) }
        }
    }

    private static let vaultTabs: Set<String> = [
        SettingsTab.vault, SettingsTab.security, SettingsTab.sync, SettingsTab.agent, SettingsTab.diagnostics,
    ]

    @ViewBuilder private var pane: some View {
        switch tab {
        case SettingsTab.appearance: AppearanceSettingsView()
        case SettingsTab.editor: EditorSettingsView()
        case SettingsTab.vault: VaultSettingsView()
        case SettingsTab.security: SecuritySettingsView()
        case SettingsTab.sync: SyncSettingsView()
        case SettingsTab.tasks: TaskSettingsView()
        case SettingsTab.agent: AgentSettingsView()
        case SettingsTab.diagnostics: DiagnosticsSettingsView()
        default: GeneralSettingsView()
        }
    }
}

/// Mode, themes for the light and dark appearance, the accent, the options of the themes and the user themes.
struct AppearanceSettingsView: View {
    @Environment(\.chrome) private var chrome
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        @Bindable var model = appearance
        let active = appearance.active(colorScheme, contrast)
        Form {
            Section {
                LabeledContent("Appearance") {
                    AppSegmentedControl(
                        options: AppearanceMode.allCases.map { ($0, Text($0.title)) },
                        selection: Binding(get: { model.settings.mode }, set: { model.setMode($0) }))
                }
                LabeledContent("Note Surface") {
                    AppSegmentedControl(
                        options: NoteSurface.allCases.map { ($0, Text($0.title)) },
                        selection: Binding(get: { model.settings.noteSurface }, set: { model.setNoteSurface($0) }))
                }
                Text("The editor and the preview can be light in a dark app and the other way round.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                themePicker("Light Theme", for: .light)
                themePicker("Dark Theme", for: .dark)
                Toggle(
                    "Use High Contrast when the system asks for more contrast",
                    isOn: Binding(
                        get: { model.settings.highContrastAutomatic }, set: { model.setHighContrastAutomatic($0) }))
            }
            Section("Accent Color") {
                HStack {
                    ColorPicker(
                        "Accent Color",
                        selection: Binding(
                            get: { active.effectiveAccent.color },
                            set: { if let color = $0.rgba { model.setAccent(color) } }),
                        supportsOpacity: false)
                    Spacer()
                    Button("Use Theme Accent") { model.setAccent(nil) }
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                        .disabled(model.accent == nil)
                }
            }
            sidebarFoldersSection
            optionsSection(for: active.theme)
            userThemesSection
            Section {
                HStack {
                    Spacer()
                    Button("Reset Appearance") { model.resetAll() }
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                }
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
    }

    private func themePicker(_ title: LocalizedStringKey, for appearanceKind: Appearance) -> some View {
        LabeledContent(title) {
            AppPopup(
                options: appearance.themes(for: appearanceKind).map { ($0.id, Text(verbatim: $0.localizedName())) },
                selection: Binding(
                    get: { appearance.selectedTheme(for: appearanceKind).id },
                    set: { appearance.select(theme: $0, for: appearanceKind) }))
        }
    }

    // MARK: Folders

    /// How the folders look in the sidebar: the same for every theme.
    private var sidebarFoldersSection: some View {
        Section {
            Toggle(
                "Bold Folders",
                isOn: Binding(get: { appearance.settings.boldFolders }, set: { appearance.setBoldFolders($0) }))
            FoldersField(
                label: String(localized: "Dimmed Folders"), stored: appearance.settings.dimFolders,
                hint: String(localized: "Dimmed folders hint")
            ) { appearance.setDimFolders($0) }
        } header: {
            Text("Sidebar Folders")
        }
    }

    // MARK: Options

    @ViewBuilder private func optionsSection(for theme: Theme) -> some View {
        if !theme.options.isEmpty {
            Section {
                ForEach(theme.options, id: \.id) { option in
                    OptionRow(option: option, theme: theme)
                        // the strength of the tint has no effect while the tint is off
                        .disabled(
                            option.id == "chromeAmount"
                                && appearance.options(of: theme)["tintedChrome"]?.boolValue == false)
                }
                Button("Reset Options") { appearance.resetOptions(of: theme) }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            } header: {
                Text("Options of “\(theme.localizedName())”")
            }
        }
    }

    // MARK: User themes

    @ViewBuilder private var userThemesSection: some View {
        Section {
            if appearance.userThemes.isEmpty && appearance.problems.isEmpty {
                Text("No custom themes.").foregroundStyle(.secondary)
            }
            ForEach(appearance.userThemes, id: \.theme.id) { loaded in
                LabeledContent(loaded.theme.name, value: loaded.theme.id)
            }
            ForEach(appearance.problems) { problem in
                ThemeProblemRow(problem: problem)
            }
            HStack {
                Button("Show Themes Folder") { Self.revealThemesFolder() }
                Button("Reload Themes") {
                    appearance.reloadUserThemes()
                }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            }
        } header: {
            Text("Custom Themes")
        } footer: {
            Text(
                "Put each theme in its own folder with a theme.json file, in the folder above or in .note62/themes in a vault."
            )
        }
    }

    private static func revealThemesFolder() {
        guard let folder = AppearanceSetup.deviceThemesFolder else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }
}

/// A theme folder that did not load: what is wrong, in words.
struct ThemeProblemRow: View {
    let problem: ThemeProblem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                Text(
                    problem.source == "vault"
                        ? "The theme “\(problem.folder)” in the vault was not loaded."
                        : "The theme “\(problem.folder)” was not loaded.")
            } icon: {
                AppIconView(.alert).foregroundStyle(.orange)
            }
            .font(.callout.weight(.medium))
            ForEach(problem.issues, id: \.self) { issue in
                Text(issue)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The control of one option of a theme, by its type.
struct OptionRow: View {
    let option: ThemeOption
    let theme: Theme
    @Environment(AppearanceModel.self) private var appearance

    private var value: OptionValue { appearance.options(of: theme)[option.id] ?? option.defaultValue }
    private var label: String { option.label.resolved() }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            control
            if let hint = option.hint?.resolved() {
                Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var control: some View {
        switch option.kind {
        case .toggle:
            Toggle(label, isOn: binding(get: { $0.boolValue ?? false }, set: { .bool($0) }))
        case .slider(let low, let high, let step, _):
            LabeledContent(label) {
                if let step {
                    Slider(
                        value: binding(get: { $0.numberValue ?? low }, set: { .number($0) }), in: low...high,
                        step: step)
                } else {
                    Slider(value: binding(get: { $0.numberValue ?? low }, set: { .number($0) }), in: low...high)
                }
            }
        case .color:
            ColorPicker(
                label,
                selection: Binding(
                    get: { RGBA(hex: value.stringValue ?? "")?.color ?? .accentColor },
                    set: {
                        if let color = $0.rgba { appearance.setOption(option.id, to: .string(color.hex), theme: theme) }
                    }
                ), supportsOpacity: false)
        case .select(let choices, _):
            LabeledContent(label) {
                AppPopup(
                    options: choices.map { ($0.id, Text(verbatim: $0.label.resolved())) },
                    selection: binding(get: { $0.stringValue ?? "" }, set: { .string($0) }))
            }
        case .folders:
            FoldersField(label: label, stored: value.foldersValue ?? [], hint: option.hint?.resolved()) {
                appearance.setOption(option.id, to: .strings($0), theme: theme)
            }
        }
    }

    private func binding<T>(get: @escaping (OptionValue) -> T, set: @escaping (T) -> OptionValue) -> Binding<T> {
        Binding(
            get: { get(value) },
            set: { appearance.setOption(option.id, to: set($0), theme: theme) })
    }
}

extension OptionValue {
    var boolValue: Bool? { if case .bool(let value) = self { value } else { nil } }
    var numberValue: Double? { if case .number(let value) = self { value } else { nil } }
    var stringValue: String? { if case .string(let value) = self { value } else { nil } }
    var foldersValue: [String]? { if case .strings(let value) = self { value } else { nil } }
}

/// A list of folders typed as text; the text is kept while typing and reported on every change.
private struct FoldersField: View {
    let label: String
    let stored: [String]
    let hint: String?
    let onChange: ([String]) -> Void
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading) {
            Text(label)
            TextField("Folders, separated by commas", text: $text, prompt: Text(verbatim: ""))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
            if let hint {
                Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { text = stored.joined(separator: ", ") }
        // The list can change under the field (another theme, Reset Appearance); the text then shows the new one.
        .onChange(of: stored) { if stored != typed { text = stored.joined(separator: ", ") } }
        .onChange(of: text) { onChange(typed) }
    }

    private var typed: [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " /")) }
            .filter { !$0.isEmpty }
    }
}

/// The Editor pane: what the editor shows next to the text (docs/09).
struct EditorSettingsView: View {
    @Environment(\.chrome) private var chrome
    @AppStorage(EditorSetting.lineNumbersKey) private var lineNumbers = true
    @AppStorage(EditorSetting.fontSizeKey) private var fontSize = TextSize.default
    @AppStorage(EditorSetting.strictLineBreaksKey) private var strictLineBreaks = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Text Size") {
                    HStack {
                        Slider(
                            value: Binding(get: { TextSize.clamped(fontSize) }, set: { fontSize = $0 }),
                            in: TextSize.range, step: 1)
                        Text("\(Int(TextSize.clamped(fontSize))) pt")
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                        Button("Default Size") { fontSize = TextSize.default }
                            .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                            .disabled(TextSize.clamped(fontSize) == TextSize.default)
                    }
                }
            } footer: {
                Text("Text size hint")
            }
            Section {
                Toggle("Line Numbers", isOn: $lineNumbers)
            } footer: {
                Text("Line numbers hint")
            }
            Section {
                Toggle("Strict Line Breaks", isOn: $strictLineBreaks)
            } footer: {
                Text("Strict line breaks hint")
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
    }
}

/// The settings of the editor that the window and the palette share.
enum EditorSetting {
    /// On by default: the key is stored only once the user changes it.
    static let lineNumbersKey = "editorLineNumbers"
    /// The size of the text of the editor in points (`TextSize`); the preview follows it. Stored once changed.
    static let fontSizeKey = "editorFontSize"
    /// Off by default: the preview and the exports draw a single line break as `<br>` (docs/02). Stored once changed.
    static let strictLineBreaksKey = "editorStrictLineBreaks"
}

/// A tab of the Settings window: the icon over the name, the selected one tinted like a selected button of the app
/// (`AppButtonStyle`: the same radius and colors).
private struct SettingsTabStyle: ButtonStyle {
    let isSelected: Bool
    let colors: AppButtonColors

    func makeBody(configuration: Configuration) -> some View {
        Tab(configuration: configuration, isSelected: isSelected, colors: colors)
    }

    private struct Tab: View {
        let configuration: Configuration
        let isSelected: Bool
        let colors: AppButtonColors
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: AppButtonStyle.radius, style: .continuous)
            configuration.label
                .font(colors.font(11, .medium))
                .foregroundStyle(isSelected ? colors.accentText : colors.muted)
                .padding(.vertical, 8)
                .background(shape.fill(isSelected ? colors.accentSoft : (hovering ? colors.hover : .clear)))
                .contentShape(shape)
                .opacity(configuration.isPressed ? 0.8 : 1)
                .onHover { hovering = $0 }
        }
    }
}
