import AppKit
import IconKit
import SharedUI
import SwiftUI
import ThemeKit
import UniformTypeIdentifiers

/// The Settings window (⌘,): a list of the sections on the left in groups (Application, Vault, Agent, Advanced; docs/09)
/// and the pane of the selected one on the right.
struct SettingsView: View {
    @AppStorage(SettingsSection.storageKey) private var stored = SettingsSection.default.rawValue
    @Environment(AppearanceModel.self) private var appearance
    @Environment(ActiveSync.self) private var activeSync
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var chrome: ChromePalette { ChromePalette(appearance.active(colorScheme, contrast)) }

    /// The selected section; a stored name of the old tabs or an unknown one is mapped by `SettingsSection(stored:)`.
    private var section: SettingsSection { SettingsSection(stored: stored) }

    init() { SettingsSection.migrateLegacyStorage() }

    /// The list on the left (225 pt) and the pane next to it must both fit; the window can be made larger.
    static let minWidth: CGFloat = 780
    static let defaultWidth: CGFloat = 900
    static let minHeight: CGFloat = 480
    /// The whole list fits (computed from the groups and sections, #910), at most the visible part of the screen.
    static var defaultHeight: CGFloat {
        SettingsWindowLayout.defaultHeight(
            groupSizes: SettingsSection.Group.allCases.map { $0.sections.count }, minHeight: minHeight,
            visibleScreenHeight: NSScreen.main?.visibleFrame.height)
    }
    static let sidebarWidth: CGFloat = 225

    /// The list is a column of the buttons of the app on a solid background (no system sidebar, which is translucent).
    var body: some View {
        HStack(spacing: 0) {
            sidebar
            VStack(spacing: 0) {
                paneTopEdge
                vaultNotice
                pane
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(chrome.background)
        .environment(\.chrome, chrome)
        .frame(minWidth: Self.minWidth, idealWidth: Self.defaultWidth, maxWidth: .infinity)
        .frame(minHeight: Self.minHeight, idealHeight: Self.defaultHeight, maxHeight: .infinity)
        // An ordinary window: the system title "Settings" in its title bar, the bar in the background of the theme.
        .background(
            SettingsWindowSizing(
                minWidth: Self.minWidth, minHeight: Self.minHeight, defaultHeight: Self.defaultHeight,
                title: String(localized: "Settings"),
                background: NSColor(chrome.background))
        )
        .preferredColorScheme(appearance.preferredColorScheme)
        .tint(appearance.active(colorScheme, contrast).tint)
        #if DEBUG
        // Debug builds: `-N62SettingsTab agent` opens that pane (screenshots).
        .onAppear {
            if let name = UserDefaults.standard.string(forKey: "N62SettingsTab") { stored = name }
        }
        #endif
    }

    private var sidebar: some View {
        sectionList
            .padding(.top, SettingsWindowLayout.paneTopInset)
            .frame(width: Self.sidebarWidth)
            .frame(maxHeight: .infinity)
            // No vertical hairline: the colour of the background divides.
            .background(chrome.chrome)
    }

    private var sectionList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(SettingsSection.Group.allCases) { group in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.title)
                            .font(chrome.font(11, .semibold))
                            .foregroundStyle(chrome.muted)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 2)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(group.sections) { item in
                            Button {
                                stored = item.rawValue
                            } label: {
                                HStack(spacing: 8) {
                                    AppIconView(item.icon, size: 15).frame(width: 18)
                                    Text(item.title).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                            }
                            .buttonStyle(
                                SettingsSectionStyle(isSelected: section == item, colors: AppButtonColors(chrome))
                            )
                            .accessibilityAddTraits(section == item ? .isSelected : [])
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
        }
    }

    /// The pane has no title of its own (the title is the system one, in the title bar): only the gap above the
    /// first section.
    private var paneTopEdge: some View {
        Color.clear.frame(height: SettingsWindowLayout.paneTopInset)
    }

    /// The panes that belong to a vault say which one it is: a quiet first row above the form, on the background of
    /// the pane, below the bar (never in it).
    @ViewBuilder private var vaultNotice: some View {
        if section.appliesToVault, let vault = activeSync.service?.vault ?? activeSync.session?.vault {
            Label {
                Text("These settings apply to the vault “\(vault.name)”.")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                AppIconView(.folder)
            }
            .font(.callout)
            .foregroundStyle(chrome.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private var pane: some View {
        switch section {
        case .general: GeneralSettingsView()
        case .appearance: AppearanceSettingsView()
        case .editor: EditorSettingsView()
        case .tasks: TaskSettingsView()
        case .folders: FolderRolesSettingsView()
        case .homePage: HomePageSettingsView()
        case .search: SearchSettingsForm()
        case .attachments: AttachmentSettingsView()
        case .security: SecuritySettingsView()
        case .sync: SyncSettingsView()
        case .agents: AgentSettingsView()
        case .agentRules: AgentRulesSettingsView()
        case .mcp: AgentMcpSettingsView()
        case .agentHistory: AgentHistorySettingsView()
        case .diagnostics: DiagnosticsSettingsView()
        }
    }
}

extension SettingsSection.Group {
    /// The small heading of the group in the list.
    var title: LocalizedStringKey {
        switch self {
        case .application: "Application"
        case .vault: "Vault"
        case .agent: "Agent"
        case .advanced: "Advanced"
        }
    }
}

extension SettingsSection {
    /// The name in the list.
    var title: LocalizedStringKey {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .editor: "Editor"
        case .tasks: "Tasks and Notifications"
        case .folders: "Folders and Roles"
        case .homePage: "Home Page"
        case .search: "Search"
        case .attachments: "Attachments"
        case .security: "Security"
        case .sync: "Synchronization"
        case .agents: "Agents"
        case .agentRules: "Rules"
        case .mcp: "MCP"
        case .agentHistory: "History and Privacy"
        case .diagnostics: "Diagnostics"
        }
    }

    /// The icon in the list (Lucide, `AppIcon`).
    var icon: AppIcon {
        switch self {
        case .general: .settings
        case .appearance: .palette
        case .editor: .alignLeft
        case .tasks: .tasks
        case .folders: .folder
        case .homePage: .welcome
        case .search: .search
        case .attachments: .attachment
        case .security: .lock
        case .sync: .sync
        case .agents: .agent
        case .agentRules: .agentInstructions
        case .mcp: .network
        case .agentHistory: .history
        case .diagnostics: .tools
        }
    }
}

/// Mode, themes for the light and dark appearance, the accent, the options of the themes and the user themes.
struct AppearanceSettingsView: View {
    @Environment(\.chrome) private var chrome
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var importer = ThemeImportModel()
    @State private var isImporting = false
    @State private var themeToRemove: Theme?

    var body: some View {
        @Bindable var model = appearance
        let active = appearance.active(colorScheme, contrast)
        SettingsForm {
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
        .padding(.vertical, 4)
        .themeImportDialogs(importer)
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
                LabeledContent {
                    Button("Remove…") { themeToRemove = loaded.theme }
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(loaded.theme.name)
                        Text(loaded.theme.id).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            ForEach(appearance.problems) { problem in
                ThemeProblemRow(problem: problem)
            }
            HStack {
                Button("Import Theme…") { isImporting = true }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                Button("Reload Themes") {
                    appearance.reloadUserThemes()
                }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            }
        } header: {
            Text("Custom Themes")
        } footer: {
            Text("Themes are installed from .note62theme files: with Import Theme…, or by opening the file in Finder.")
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
}

/// A theme folder that did not load: what is wrong, in words.
struct ThemeProblemRow: View {
    let problem: ThemeProblem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                Text("The theme “\(problem.folder)” was not loaded.")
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
        SettingsForm {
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

/// A section in the list of the Settings window: the icon and the name in a row, the selected one tinted like a
/// selected button of the app (`AppButtonStyle`: the same radius and colors).
private struct SettingsSectionStyle: ButtonStyle {
    let isSelected: Bool
    let colors: AppButtonColors

    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, isSelected: isSelected, colors: colors)
    }

    private struct Row: View {
        let configuration: Configuration
        let isSelected: Bool
        let colors: AppButtonColors
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: AppButtonStyle.radius, style: .continuous)
            configuration.label
                .font(colors.font(13, .medium))
                .foregroundStyle(isSelected ? colors.accentText : colors.muted)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(shape.fill(isSelected ? colors.accentSoft : (hovering ? colors.hover : .clear)))
                .contentShape(shape)
                .opacity(configuration.isPressed ? 0.8 : 1)
                .onHover { hovering = $0 }
        }
    }
}
