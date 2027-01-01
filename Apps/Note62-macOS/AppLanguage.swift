import AppKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// The language of the app (docs/09): the language of the system when the app has it (`TextLanguage`), else English
/// (the development region), unless the person chose one in Settings › General. macOS reads the languages of an app
/// when it starts (`AppleLanguages` of the app's own defaults), so a choice shows after a restart. "Follow System"
/// removes `AppleLanguages` of the app.
enum AppLanguage: Hashable {
    case fixed(TextLanguage)
    case system

    /// The menu: every language of the app, then the system.
    static let choices = TextLanguage.allCases.map(AppLanguage.fixed) + [.system]

    static let storageKey = "appLanguage"

    /// What is stored: the code of the language, or `system`.
    var rawValue: String {
        switch self {
        case .fixed(let language): language.rawValue
        case .system: "system"
        }
    }

    /// The choice; "Follow System" until the person chooses.
    static var stored: AppLanguage {
        let code = UserDefaults.standard.string(forKey: storageKey)
        return TextLanguage.allCases.first { $0.rawValue == code }.map(AppLanguage.fixed) ?? .system
    }

    /// The names of the languages are written in the language itself, so that they can be found from any other.
    var title: Text {
        switch self {
        case .fixed(let language): Text(verbatim: language.nativeName)
        case .system: Text("Follow System")
        }
    }

    /// The localization of the app that "Follow System" resolves to: the preferred languages of the system matched
    /// against the localizations the app has, else its development localization (a system in German runs it in English).
    static var systemLocalization: String {
        let global = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)
        let preferred = (global?["AppleLanguages"] as? [String]) ?? Locale.preferredLanguages
        return SystemLanguage.localization(
            preferred: preferred, available: Bundle.main.localizations, development: Bundle.main.developmentLocalization
        )
    }

    /// Remembers the choice and gives it to macOS for the next start.
    static func choose(_ language: AppLanguage) {
        UserDefaults.standard.set(language.rawValue, forKey: storageKey)
        apply(language)
    }

    private static func apply(_ language: AppLanguage) {
        switch language {
        case .system: UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        default: UserDefaults.standard.set([language.rawValue], forKey: "AppleLanguages")
        }
    }

    /// Starts the app again (a second instance) and ends this one.
    static func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

/// Settings › General: the language of the app, the mode notes open in, what the app does at the start and whether
/// it opens at login.
struct GeneralSettingsView: View {
    @Environment(\.chrome) private var chrome
    @Environment(ActiveSync.self) private var active
    @State private var language = AppLanguage.stored
    @AppStorage(DefaultViewMode.storageKey) private var defaultMode = DefaultViewMode.lastUsed
    @AppStorage(StartupBehavior.storageKey) private var startup = StartupBehavior.restore
    /// The language the running app started with, to tell whether the choice differs from it.
    @State private var running = Bundle.main.preferredLocalizations.first ?? "en"

    private var startupChoices: [StartupBehavior] {
        StartupBehavior.choices(openVaultHomePage: active.session?.homePage, current: startup)
    }

    /// The choice is not the language the app runs in ("Follow System": the language of the system is).
    private var needsRestart: Bool {
        (language == .system ? AppLanguage.systemLocalization : language.rawValue) != running
    }

    var body: some View {
        SettingsForm {
            Section {
                LabeledContent("Language") {
                    AppPopup(options: AppLanguage.choices.map { ($0, $0.title) }, selection: $language)
                }
                .onChange(of: language) { AppLanguage.choose(language) }
                if needsRestart {
                    HStack {
                        Text("The language changes when Note62 is started again.")
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button("Restart Now") { AppLanguage.relaunch() }
                            .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    }
                }
            } footer: {
                Text("Note62 follows the language of the system when it has it, otherwise it is in English.")
                    .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Open Notes In") {
                    AppPopup(options: DefaultViewMode.allCases.map { ($0, $0.title) }, selection: $defaultMode)
                }
            } footer: {
                Text("The mode a note opens in. “Last Used” keeps the mode you chose most recently.")
                    .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("When Note62 Starts") {
                    AppPopup(options: startupChoices.map { ($0, $0.title) }, selection: $startup)
                }
            } footer: {
                Text("When Note62 Starts hint")
                    .foregroundStyle(.secondary)
            }
            LoginItemSection(model: LoginItem.model)
                .environment(\.themePalette, chrome)
        }
    }
}

extension DefaultViewMode {
    /// "Last used" is the app's own wording; the other names are those of the mode switch.
    var title: Text {
        switch self {
        case .lastUsed: Text("Last Used")
        case .editor: Text("Editor")
        case .split: Text("Side by Side")
        case .preview: Text("Preview")
        }
    }
}

extension StartupBehavior {
    var title: Text {
        switch self {
        case .restore: Text("Reopen Last Vault and Tabs")
        case .homePage: Text("Open Last Vault With Home Page")
        case .empty: Text("Start With an Empty Window")
        }
    }
}
