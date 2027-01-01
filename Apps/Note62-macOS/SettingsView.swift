import AppKit
import IconKit
import SharedUI
import SwiftUI
import ThemeKit

/// The Settings window (⌘,): a list of the sections on the left in groups (Application, Vault, Agent, Advanced; docs/09)
/// and the pane of the selected one on the right.
struct SettingsView: View {
    @AppStorage(SettingsSection.storageKey) private var stored = SettingsSection.default.rawValue
    @Environment(AppearanceModel.self) private var appearance
    @Environment(ActiveSync.self) private var activeSync
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var chrome: ChromePalette { ChromePalette(appearance.active(colorScheme, contrast)).onDialog(cards: true) }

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
    /// The list grows up to this width when a name of a section is longer (#1624).
    static let sidebarMaxWidth: CGFloat = 290

    /// The list is a column of the buttons of the app on a solid background (no system sidebar, which is translucent).
    var body: some View {
        HStack(spacing: 0) {
            sidebar
            pane
                // The gap and the notice are scrolled with the pane, which has no title of its own (the title is the
                // system one, in the title bar).
                .settingsScrollTop { vaultNotice }
                // Another section starts at its top.
                .id(section)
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
        .appIconLines(of: appearance.active(colorScheme, contrast), contrast)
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
            .settingsScrollTop()
            .frame(minWidth: Self.sidebarWidth, maxWidth: Self.sidebarMaxWidth)
            .fixedSize(horizontal: true, vertical: false)
            .frame(maxHeight: .infinity)
            // No vertical hairline: the colour of the background divides. It goes on under the title bar.
            .settingsColumn(chrome.chrome)
    }

    private var sectionList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(SettingsSection.Group.allCases) { group in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.title)
                            .font(chrome.font(11, .semibold))
                            .foregroundStyle(chrome.sectionHeading)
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
                                SettingsSectionStyle(isSelected: section == item, palette: chrome)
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

    /// The panes that belong to a vault say which one it is: a quiet first row above the form, on the background of
    /// the pane, below the bar (never in it). It goes away with the form when that is scrolled.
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
        case .menuBar: MenuBarSettingsView()
        case .support: SupportSettingsView()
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
        case .menuBar: "Menu Bar"
        case .support: "Support"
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
        case .menuBar: .openWindow
        case .support: .heart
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

/// A theme folder that did not load, or only without its `preview.css`: what is wrong, in words.
struct ThemeProblemRow: View {
    let problem: ThemeProblem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                if let notice = problem.notice {
                    Text(verbatim: notice)
                } else {
                    Text("The theme “\(problem.folder)” was not loaded.")
                }
            } icon: {
                AppIconView(.alert).foregroundStyle(.stateWarning)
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

/// A list of folders typed as text; the text is kept while typing and reported on every change.
struct FoldersField: View {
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
                .formField()
            if let hint {
                Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { text = stored.joined(separator: ", ") }
        // The list can change under the field (another theme, Reset Appearance); the text then shows the new one.
        .onChange(of: stored) { if stored != typed { text = stored.joined(separator: ", ") } }
        .onChange(of: text) { onChange(typed) }
    }

    private var typed: [String] { FolderListText.folders(in: text) }
}

/// The Editor pane: what the editor shows next to the text (docs/09).
struct EditorSettingsView: View {
    @AppStorage(EditorSetting.lineNumbersKey) private var lineNumbers = true
    @AppStorage(EditorSetting.strictLineBreaksKey) private var strictLineBreaks = false

    var body: some View {
        SettingsForm {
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
        .safeAreaPadding(.vertical, 4)
    }
}

/// The settings of the editor that the window and the palette share.
enum EditorSetting {
    /// On by default: the key is stored only once the user changes it.
    static let lineNumbersKey = "editorLineNumbers"
    /// The size of the text of the editor in points (`TextSize`); the preview follows it. Stored once changed.
    static let fontSizeKey = EditorPreferences.textSizeKey
    /// Off by default: the preview and the exports draw a single line break as `<br>` (docs/02). Stored once changed.
    static let strictLineBreaksKey = EditorPreferences.strictLineBreaksKey
}

/// A section in the list of the Settings window: the icon and the name in a row, the selected one tinted like a
/// selected button of the app (`AppButtonStyle`: the same radius and colors).
private struct SettingsSectionStyle: ButtonStyle {
    let isSelected: Bool
    let palette: ChromePalette

    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, isSelected: isSelected, palette: palette)
    }

    private struct Row: View {
        let configuration: Configuration
        let isSelected: Bool
        let palette: ChromePalette
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(palette.font(13, .medium))
                .foregroundStyle(isSelected ? palette.accentText : palette.muted)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RowTile(
                        isSelected: isSelected, isHovered: hovering, palette: palette, radius: AppButtonStyle.radius,
                        inset: 10)
                )
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.8 : 1)
                .onHover { hovering = $0 }
        }
    }
}
