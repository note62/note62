import AgentKit
import Foundation

// The limits of the agent that is active in the panel (docs/08, "Limity agenta"; docs/09, status bar). The values
// come with what the agent sends anyway; nothing here asks a model for them.

extension AgentPanelModel {
    /// What the status bar shows at `now`; `nil` while the agent has said nothing.
    public func quotaSummary(at now: Date) -> AgentQuotaSummary? {
        AgentQuotaSummary(quota, now: now)
    }

    /// Whether the limits can be read again without asking a model. They cannot today: ACP has no request for them
    /// and the direct API reports them only with an answer, so they are refreshed by the next reply of the agent.
    public var canRefreshQuota: Bool { false }

    /// Reads the limits again where that needs no request to a model. It never sends a prompt; today there is
    /// nothing to read (see `canRefreshQuota`), so it does nothing.
    public func refreshQuota() {
        guard canRefreshQuota else { return }
    }

    /// Takes what the agent reported: the newer values replace the older ones of the same part.
    func recordQuota(_ update: AgentQuotaUpdate) {
        guard !update.isEmpty else { return }
        let now = clock()
        quota = (quota ?? AgentQuota(updatedAt: now)).applying(update, at: now)
    }
}
