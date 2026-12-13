import AgentKit
import Foundation
import IntelligenceKit
import VaultKit

extension AgentPanelModel {
    /// The settings that apply to this vault: its own when it has them, otherwise the global ones.
    var effective: AgentSettings {
        // The settings of a vault are cached outside the observation; the revision is observed, so a view that reads
        // `effective` is redrawn when they change.
        _ = settings.overrideRevision
        return settings.settings(for: vault.id)
    }

    /// An ACP agent of the settings that apply to this vault.
    func acpAgent(_ id: String) -> ACPAgentSetting? { effective.acpAgents.first { $0.id == id } }

    func prepareSession() throws -> AgentSession {
        guard let index = indexProvider() else { throw AgentError.malformedResponse("The index is not ready.") }
        let current = effective
        if let built, built.index === index {
            let sameRestrictions =
                built.excludedFolders == current.excludedFolders
                && built.allowsProposals == current.permission.allowsProposals
            if sameRestrictions { return built.session }
        }
        let excluded = effective.excludedFolders
        let proposals = ProposalStore(vault: vault, excludedFolders: excluded)
        let configuration = VaultToolsConfiguration(
            vault: vault, index: index, proposals: proposals, excludedFolders: excluded)
        let provider: any AgentProvider =
            backend == .onDevice
            ? OnDeviceProvider(model: onDevice)
            : LiveProvider(box: selectionBox, secrets: settings.secrets, make: makeProvider)
        let allowsProposals = effective.permission.allowsProposals
        // The "Read" level offers the agent no tool that changes a note.
        let tools = vaultTools(configuration).filter {
            allowsProposals || !["propose_edit", "create_note"].contains($0.spec.name)
        }
        let session = AgentSession(
            provider: provider, tools: tools, proposals: proposals, access: configuration.access,
            systemPrompt: AgentSession.systemPrompt(
                instructions: effective.instructions, allowsProposals: allowsProposals),
            history: handoffMessages)
        handoff = []
        built = Built(
            session: session, proposals: proposals, excludedFolders: excluded, allowsProposals: allowsProposals,
            index: index)
        return session
    }

    /// The store the proposals of the running conversation live in (the API session's or the ACP client's).
    var activeProposals: ProposalStore? {
        if backend.usesACP { return acp.run?.proposals ?? acp.lastProposals }
        return built?.proposals
    }

    /// Passes the changes of the vault to the running ACP client.
    func forwardVaultChanges(_ stream: AsyncStream<[VaultChange]>) {
        changesTask = Task { [weak self] in
            for await batch in stream {
                guard let self, !isShutDown else { return }
                // A remote agent works on the server: what changes here is not its work (the runs of the synchronization
                // tell what came from the server).
                // Whatever the vault holds is what a remote agent's copy has to be compared with, from the moment a
                // connection begins to be made (there may be no run yet).
                if !batch.isEmpty { noteVaultChange() }
                guard let run = acp.run else { continue }
                if run.launched.isRemote { continue }
                await run.client.vaultDidChange(batch)
            }
        }
    }
}

extension AgentSettingsModel {
    /// The command to start an ACP agent of the settings that apply to a vault, with the values of its secret
    /// variables from the secret store.
    func launchCommand(for id: String, vault: UUID) async -> ACPAgentCommand? {
        guard let agent = settings(for: vault).acpAgents.first(where: { $0.id == id }) else { return nil }
        var command = agent.command
        for variable in agent.secretVariables {
            if let value = try? await secrets.secret(for: secretAccount(agent: id, variable: variable)) {
                command.environment[variable] = value
            }
        }
        return command
    }
}
