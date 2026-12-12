import AgentKit
import Foundation
import IntelligenceKit

extension AgentPanelModel {
    /// The settings that apply to this vault: its own when it has them, otherwise the global ones.
    var effective: AgentSettings { settings.settings(for: vault.id) }

    func prepareSession() throws -> AgentSession {
        guard let index = indexProvider() else { throw AgentError.malformedResponse("The index is not ready.") }
        if let built, built.index === index, built.excludedFolders == effective.excludedFolders {
            return built.session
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
                instructions: effective.instructions, allowsProposals: allowsProposals))
        built = Built(session: session, proposals: proposals, excludedFolders: excluded, index: index)
        return session
    }
}
