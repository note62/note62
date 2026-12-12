import AppKit
import SwiftUI

/// The language of the app (docs/09): English unless the person chose another one in Settings › General. macOS
/// reads the languages of an app when it starts (`AppleLanguages` of the app's own defaults), so a change shows
/// after a restart; the first start of the app, which has not chosen yet, restarts once into the default.
enum AppLanguage: String, CaseIterable, Identifiable {
    case english = "en"
    case czech = "cs"
    case system

    var id: String { rawValue }

    static let storageKey = "appLanguage"
    /// Set on the process that the app started to apply the language, so that it does not start itself again.
    private static let relaunchedKey = "N62_LANGUAGE_RELAUNCHED"

    /// The choice, English when there is none.
    static var stored: AppLanguage {
        UserDefaults.standard.string(forKey: storageKey).flatMap(AppLanguage.init) ?? .english
    }

    /// The names of the languages are written in the language itself, so that they can be found from any other.
    var title: Text {
        switch self {
        case .english: Text(verbatim: "English")
        case .czech: Text(verbatim: "Čeština")
        case .system: Text("Follow System")
        }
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

    /// At the start: the choice (English by default) is handed to macOS; when this start already runs in another
    /// language (the first one, on a system in Czech), the app starts itself again, once.
    static func applyAtLaunch() {
        let environment = ProcessInfo.processInfo.environment
        let arguments = CommandLine.arguments
        // A run with a language on the command line, or a Debug run for automation (`-N62…`), is left alone: it
        // must not change the settings of the person.
        guard !arguments.contains("-AppleLanguages"), !arguments.contains(where: { $0.hasPrefix("-N62") }) else {
            return
        }
        let wanted = stored
        apply(wanted)
        guard wanted != .system, environment[relaunchedKey] == nil,
            Bundle.main.preferredLocalizations.first != wanted.rawValue
        else { return }
        relaunch()
    }

    /// Starts the app again (a second instance) and ends this one.
    static func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.environment = ProcessInfo.processInfo.environment.merging([relaunchedKey: "1"]) { $1 }
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

/// Settings › General: the language of the app.
struct GeneralSettingsView: View {
    @State private var language = AppLanguage.stored
    /// The language the running app started with, to tell whether the choice differs from it.
    @State private var running = Bundle.main.preferredLocalizations.first ?? "en"

    /// The choice is not the language the app runs in ("Follow System": the language of the system is).
    private var needsRestart: Bool {
        let system = Locale.preferredLanguages.first.map { String($0.prefix(2)) } ?? "en"
        return (language == .system ? system : language.rawValue) != running
    }

    var body: some View {
        Form {
            Section {
                Picker("Language", selection: $language) {
                    ForEach(AppLanguage.allCases) { item in item.title.tag(item) }
                }
                .onChange(of: language) { AppLanguage.choose(language) }
                if needsRestart {
                    HStack {
                        Text("The language changes when Note62 is started again.")
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button("Restart Now") { AppLanguage.relaunch() }
                    }
                }
            } footer: {
                Text("Note62 is in English unless you choose another language.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
    }
}
