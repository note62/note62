import AppKit
import SharedUI
import SwiftUI
import ThemeKit

/// The language of the app (docs/09): the language of the system when the app has it (Czech, English), else English
/// (the development region), unless the person chose one in Settings › General. macOS reads the languages of an app
/// when it starts (`AppleLanguages` of the app's own defaults), so a choice shows after a restart. "Follow System"
/// removes `AppleLanguages` of the app.
enum AppLanguage: String, CaseIterable, Identifiable {
    case english = "en"
    case czech = "cs"
    case system

    var id: String { rawValue }

    static let storageKey = "appLanguage"

    /// The choice; "Follow System" until the person chooses.
    static var stored: AppLanguage {
        UserDefaults.standard.string(forKey: storageKey).flatMap(AppLanguage.init) ?? .system
    }

    /// The names of the languages are written in the language itself, so that they can be found from any other.
    var title: Text {
        switch self {
        case .english: Text(verbatim: "English")
        case .czech: Text(verbatim: "Čeština")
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

/// Settings › General: the language of the app, the mode notes open in and what the app does at the start.
struct GeneralSettingsView: View {
    @Environment(\.chrome) private var chrome
    @State private var language = AppLanguage.stored
    @AppStorage(DefaultViewMode.storageKey) private var defaultMode = DefaultViewMode.lastUsed
    @AppStorage(StartupBehavior.storageKey) private var startup = StartupBehavior.restore
    @AppStorage(CaptureDesk.iconEnabledKey) private var menuBarIcon = CaptureDesk.iconEnabledByDefault
    @AppStorage(CaptureDesk.targetKey) private var captureTarget = CaptureDesk.Target.capture.rawValue
    /// The language the running app started with, to tell whether the choice differs from it.
    @State private var running = Bundle.main.preferredLocalizations.first ?? "en"

    /// The choice is not the language the app runs in ("Follow System": the language of the system is).
    private var needsRestart: Bool {
        (language == .system ? AppLanguage.systemLocalization : language.rawValue) != running
    }

    var body: some View {
        SettingsForm {
            Section {
                LabeledContent("Language") {
                    AppPopup(options: AppLanguage.allCases.map { ($0, $0.title) }, selection: $language)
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
                    AppPopup(options: StartupBehavior.allCases.map { ($0, $0.title) }, selection: $startup)
                }
            } footer: {
                Text("Reopening brings back the vault you used last with its tabs. An empty window shows your vaults.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Show Icon in the Menu Bar", isOn: $menuBarIcon)
                if menuBarIcon { ShortcutRecorder() }
                // Daily notes can be off (the folder role "Journal" is unused): then the desk keeps the quick note.
                if menuBarIcon, MenuBarController.shared.dailyNotesAvailable {
                    LabeledContent("Menu Bar Window Writes To") {
                        AppPopup(
                            options: [
                                (CaptureDesk.Target.capture.rawValue, Text("Quick Note")),
                                (CaptureDesk.Target.dailyNote.rawValue, Text("Today’s Note")),
                            ], selection: $captureTarget)
                    }
                }
            } footer: {
                Text(
                    """
                    The icon opens a small window for quick notes (its note is chosen in Settings › Folders and Roles). \
                    While it is on, Note62 \
                    keeps running after the last window is closed.
                    """
                )
                .foregroundStyle(.secondary)
            }
        }
        .scrollDisabled(true)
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
        case .empty: Text("Start With an Empty Window")
        }
    }
}
