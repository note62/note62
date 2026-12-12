import AgentKit
import Foundation
import SharedUI

/// Which distribution the running build belongs to. The direct version (Developer ID, Hardened Runtime, no App
/// Sandbox) is the same code compiled with `NOTE62_DIRECT` and different entitlements (docs/11, ADR 0004).
enum BuildFlavor {
    #if NOTE62_DIRECT
    static let isDirect = true
    #else
    static let isDirect = false
    #endif

    /// Local ACP agents cannot be started from the sandboxed Mac App Store build only.
    static var isSandboxed: Bool { ACPSupport.isSandboxed(isDirectBuild: isDirect) }
}

extension AgentPanelModel {
    /// The panel of a release build: the direct version is never treated as sandboxed.
    static func forBuild(
        session: VaultSession, settings: AgentSettingsModel, providerFactory: ProviderFactory?,
        mcpServers: @escaping @MainActor (ACPAgentCapabilities) -> [ACPMCPServer], historyDirectory: URL? = nil
    ) -> AgentPanelModel {
        AgentPanelModel(
            session: session, settings: settings, providerFactory: providerFactory,
            acpLauncher: ACPLauncher.system(isDirectBuild: BuildFlavor.isDirect), isSandboxed: BuildFlavor.isSandboxed,
            mcpServers: mcpServers, historyDirectory: historyDirectory)
    }
}
