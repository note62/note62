import Foundation

/// What the agent is doing, for the status bar (docs/09).
public enum AgentActivity: Sendable, Equatable {
    case idle
    /// A turn is running.
    case running
    /// A proposal or a permission question waits for the user.
    case waitingForApproval
}

extension AgentPanelModel {
    /// The state of the agent now: waiting for the user wins over running, because the turn cannot go on.
    public var activity: AgentActivity {
        let waiting = entries.contains { entry in
            switch entry.kind {
            case .proposal(let proposal, _, _): proposal.status == .pending
            case .permission(let card): card.state == .pending
            default: false
            }
        }
        if waiting { return .waitingForApproval }
        return isRunning ? .running : .idle
    }
}
