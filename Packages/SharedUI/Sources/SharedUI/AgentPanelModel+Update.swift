import AgentKit
import Foundation

extension AgentPanelModel {
    /// Looks for a newer version of the local npm agent that has just started (#813). It runs beside the
    /// conversation and never waits for the network; a failure shows nothing.
    func checkForAgentUpdate(installedVersion: String?) {
        guard let updateChecker, case .acp(let id) = backend, let agent = acpAgent(id) else { return }
        let command = agent.command
        updateTask?.cancel()
        updateTask = Task { [weak self] in
            let notice = await updateChecker.notice(for: command, installedVersion: installedVersion)
            guard !Task.isCancelled, let self, !isShutDown, case .acp(id) = backend else { return }
            agentUpdate = notice
        }
    }

    /// The cross of the card: this newest version is not offered again.
    public func dismissAgentUpdate() {
        guard let notice = agentUpdate else { return }
        updateChecker?.dismiss(notice)
        agentUpdate = nil
    }
}
