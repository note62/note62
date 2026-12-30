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
        guard let index = indexProvider() else {
            throw AgentError.malformedResponse(String(localized: "The search index is not available."))
        }
        let current = effective
        if let built, built.index === index {
            if built.excludedFolders == current.excludedFolders { return built.session }
        }
        let excluded = effective.excludedFolders
        // The rules of the vault (AGENTS.md) are read when a conversation starts; a change applies to the next one.
        let rules = VaultRules.loadWithPaths(access: AgentNoteAccess(vault: vault, excludedFolders: excluded))
        let proposals = ProposalStore(vault: vault, excludedFolders: excluded)
        let configuration = VaultToolsConfiguration(
            vault: vault, index: index, proposals: proposals, excludedFolders: excluded)
        let provider: any AgentProvider = LiveProvider(box: selectionBox, secrets: settings.secrets, make: makeProvider)
        let session = AgentSession(
            provider: provider, tools: vaultTools(configuration), proposals: proposals, access: configuration.access,
            systemPrompt: apiSystemPrompt(vaultRules: rules?.text), history: handoffMessages)
        handoff = []
        built = Built(
            session: session, proposals: proposals, excludedFolders: excluded, index: index,
            vaultRulePaths: rules?.paths ?? [])
        return session
    }

    /// The system prompt of a session of the direct API. The turns handed over arrive as the model's own messages, so
    /// their claims are disowned here (#1209).
    func apiSystemPrompt(vaultRules: String?) -> String {
        let prompt = AgentSession.systemPrompt(allowsProposals: true, vaultRules: vaultRules)
        guard !handoff.isEmpty else { return prompt }
        let others = "Earlier messages of this conversation may come from another agent."
        return prompt + "\n\n" + others + " " + Self.earlierClaimsNote
    }

    /// The store the proposals of the running conversation live in (the API session's; an ACP agent writes its files itself).
    var activeProposals: ProposalStore? {
        if backend.usesACP { return nil }
        return built?.proposals
    }

    /// Tells a remote agent's connection that the vault changed.
    func forwardVaultChanges(_ stream: AsyncStream<[VaultChange]>) {
        changesTask = Task { [weak self] in
            for await batch in stream {
                guard let self, !isShutDown else { return }
                // A remote agent works on the server: what changes here is not its work (the runs of the synchronization
                // tell what came from the server).
                // Whatever the vault holds is what a remote agent's copy has to be compared with, from the moment a
                // connection begins to be made (there may be no run yet).
                if !batch.isEmpty { noteVaultChange() }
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
