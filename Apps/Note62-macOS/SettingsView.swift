import AppKit
import SharedUI
import SwiftUI
import ThemeKit

/// The Settings window (⌘,): the General pane (language), the Appearance pane (docs/09, docs/14), the Editor pane (line numbers), the Synchronization pane (docs/06), the Tasks pane (notifications, docs/07) and the Agent pane.
struct SettingsView: View {
    @AppStorage(SettingsTab.storageKey) private var tab = SettingsTab.appearance
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            AppearanceSettingsView()
                .tabItem { Label("Appearance", systemImage: "paintpalette") }
                .tag(SettingsTab.appearance)
            EditorSettingsView()
                .tabItem { Label("Editor", systemImage: "text.alignleft") }
                .tag(SettingsTab.editor)
            SyncSettingsView()
                .tabItem { Label("Synchronization", systemImage: "arrow.triangle.2.circlepath") }
                .tag(SettingsTab.sync)
            TaskSettingsView()
                .tabItem { Label("Tasks", systemImage: "checklist") }
                .tag(SettingsTab.tasks)
            AgentSettingsView()
                .tabItem { Label("Agent", systemImage: "sparkles") }
                .tag(SettingsTab.agent)
        }
        .frame(width: 520)
        .preferredColorScheme(appearance.preferredColorScheme)
        .tint(appearance.active(colorScheme, contrast).tint)
        #if DEBUG
        // Debug builds: `-N62SettingsTab agent` opens that pane (screenshots).
        .onAppear {
            if let name = UserDefaults.standard.string(forKey: "N62SettingsTab") { tab = name }
        }
        #endif
    }
}

/// Mode, themes for the light and dark appearance, the accent, the options of the themes and the user themes.
struct AppearanceSettingsView: View {
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        @Bindable var model = appearance
        let active = appearance.active(colorScheme, contrast)
        Form {
            Section {
                Picker("Appearance", selection: Binding(get: { model.settings.mode }, set: { model.setMode($0) })) {
                    ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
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
                        .disabled(model.accent == nil)
                }
            }
            optionsSection(for: active.theme)
            userThemesSection
            Section {
                HStack {
                    Spacer()
                    Button("Reset Appearance", role: .destructive) { model.resetAll() }
                }
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
    }

    private func themePicker(_ title: LocalizedStringKey, for appearanceKind: Appearance) -> some View {
        Picker(
            title,
            selection: Binding(
                get: { appearance.selectedTheme(for: appearanceKind).id },
                set: { appearance.select(theme: $0, for: appearanceKind) })
        ) {
            ForEach(appearance.themes(for: appearanceKind), id: \.id) { theme in
                Text(theme.localizedName()).tag(theme.id)
            }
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
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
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
            Picker(label, selection: binding(get: { $0.stringValue ?? "" }, set: { .string($0) })) {
                ForEach(choices, id: \.id) { Text($0.label.resolved()).tag($0.id) }
            }
        case .folders:
            FoldersField(label: label, option: option, theme: theme)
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

/// A list of folders typed as text; the text is kept while typing and stored on every change.
private struct FoldersField: View {
    let label: String
    let option: ThemeOption
    let theme: Theme
    @Environment(AppearanceModel.self) private var appearance
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading) {
            Text(label)
            TextField("Folders, separated by commas", text: $text, prompt: Text("Projects, Archive/2024"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
        }
        .onAppear {
            text = (appearance.options(of: theme)[option.id]?.foldersValue ?? []).joined(separator: ", ")
        }
        .onChange(of: text) {
            let folders = text.split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " /")) }
            appearance.setOption(option.id, to: .strings(folders.filter { !$0.isEmpty }), theme: theme)
        }
    }
}

/// The Editor pane: what the editor shows next to the text (docs/09).
struct EditorSettingsView: View {
    @AppStorage(EditorSetting.lineNumbersKey) private var lineNumbers = true
    @AppStorage(EditorSetting.fontSizeKey) private var fontSize = TextSize.default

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
}
