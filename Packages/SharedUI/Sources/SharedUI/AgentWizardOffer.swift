import Foundation
import VaultKit

/// The offer of the `AGENTS.md` wizard in the agent panel (#824, part C): a quiet strip shown while the vault has no
/// `AGENTS.md`. Closing it is remembered per vault (by the id in its manifest), so it never comes back for that vault.
public struct AgentWizardOffer {
    static let defaultsKey = "N62AgentWizardOfferDismissed"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// Ids of the vaults whose strip was closed.
    private var dismissed: Set<String> {
        Set(defaults.stringArray(forKey: Self.defaultsKey) ?? [])
    }

    public func isDismissed(vaultID: UUID) -> Bool { dismissed.contains(vaultID.uuidString) }

    public func dismiss(vaultID: UUID) {
        defaults.set(dismissed.union([vaultID.uuidString]).sorted(), forKey: Self.defaultsKey)
    }

    /// Whether the strip is shown: the vault has no rules (a locked `AGENTS.md` counts as having them) and the strip
    /// was not closed.
    @MainActor public func isShown(for session: VaultSession) -> Bool {
        isShown(vaultID: session.vault.manifest.vaultID, hasRules: session.hasAnyAgentInstructions)
    }

    func isShown(vaultID: UUID, hasRules: Bool) -> Bool {
        !hasRules && !isDismissed(vaultID: vaultID)
    }
}

extension VaultSession {
    /// `AGENTS.md`, plain or locked. Read from the tree, like `hasAgentInstructions`.
    public var hasAnyAgentInstructions: Bool {
        hasAgentInstructions || root.item(at: Self.agentInstructionsPath + ".n62lock") != nil
    }
}
