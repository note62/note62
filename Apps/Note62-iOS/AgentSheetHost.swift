import AgentKit
import SharedUI
import SwiftUI
import VaultKit

/// The agent of one open vault on iOS: the settings of the device and the panel model of the vault, shared with the
/// Mac (`AgentPanelModel`). The panel is made when the sheet is first opened, so a vault that never uses the agent
/// pays nothing.
@MainActor
@Observable
final class AgentSheetHost {
    /// The agent settings are kept per device (not in the vault), the keys in the Keychain.
    static let settings = AgentSettingsModel(store: UserDefaultsAgentSettingsStore(), secrets: KeychainSecretStore())

    @ObservationIgnored private let session: VaultSession
    @ObservationIgnored private var made: AgentPanelModel?

    init(session: VaultSession) { self.session = session }

    var settings: AgentSettingsModel { Self.settings }

    /// The panel model of the vault. iOS starts no processes, so the sandbox flag keeps local agents out; remote agents
    /// and the providers of the direct API are what the sheet offers (`AgentPlatformPolicy.iOS`).
    var panel: AgentPanelModel {
        if let made { return made }
        let panel = AgentPanelModel(session: session, settings: settings, isSandboxed: true)
        panel.conform(to: .iOS)
        made = panel
        return panel
    }

    /// Ends the running turn when the vault is closed.
    func shutdown() {
        made?.shutdown()
        made = nil
    }
}
