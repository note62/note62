import AgentKit
import SharedUI
import SwiftUI
import VaultKit

/// The agent of one open vault on iOS: the settings of the device and the panel model of the vault, shared with the
/// Mac (`AgentPanelModel`). The panel is made when the agent is first shown, or when the vault opens with saved
/// conversations, so a vault that never uses the agent pays nothing.
@MainActor
@Observable
final class AgentSheetHost {
    /// The agent settings are kept per device (not in the vault), the keys in the Keychain.
    static let settings: AgentSettingsModel = {
        let settings = AgentSettingsModel(store: UserDefaultsAgentSettingsStore(), secrets: KeychainSecretStore())
        settings.remoteSecurity = RemoteAgentSecurity.live
        return settings
    }()

    @ObservationIgnored private let session: VaultSession
    @ObservationIgnored private var made: AgentPanelModel?

    /// A note to show once the sheet is gone (the rules of the vault from the settings of the agent).
    @ObservationIgnored var noteToOpen: String?

    init(session: VaultSession) { self.session = session }

    var settings: AgentSettingsModel { Self.settings }

    /// The panel model of the vault. iOS starts no processes, so the sandbox flag keeps local agents out; remote agents
    /// and the providers of the direct API are what the sheet offers (`AgentPlatformPolicy.iOS`).
    var panel: AgentPanelModel {
        if let made { return made }
        // The conversations are kept on the device, outside the vault, as on the Mac: they outlive the vault window and
        // the app (docs/08).
        let panel = AgentPanelModel(
            session: session, settings: settings, isSandboxed: true,
            historyDirectory: AgentPanelModel.historyDirectory(for: session.vault))
        panel.conform(to: .iOS)
        made = panel
        return panel
    }

    /// Makes the panel when the vault opens if it already has saved conversations: the panel follows the protection of
    /// the notes, and a note locked before the sheet is first opened must seal the conversations that quote it (docs/16).
    func followHistoryProtection() {
        guard made == nil, let directory = AgentPanelModel.historyDirectory(for: session.vault),
            FileManager.default.fileExists(atPath: directory.path)
        else { return }
        _ = panel
    }

    /// Writes the conversation to the disk (the app leaves the foreground, where the system may end it unannounced).
    func saveHistory() { made?.persistHistory() }

    /// Ends the running turn when the vault is closed.
    func shutdown() {
        made?.shutdown()
        made = nil
    }
}

extension EnvironmentValues {
    /// Closes the agent and shows a note of the vault (the rules of the vault, from the settings of the agent).
    @Entry var openAgentNote = EnvironmentAction<String> { _ in }
}
