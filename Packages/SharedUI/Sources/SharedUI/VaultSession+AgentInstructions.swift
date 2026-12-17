import VaultKit

extension VaultSession {
    /// The rules of the vault for agents: `AGENTS.md` in its root (#683).
    public static let agentInstructionsPath = AgentInstructionChain.fileName

    /// Whether the root of the vault holds `AGENTS.md` as a plain note. A locked one (`AGENTS.md.n62lock`) is not the
    /// rules: agents never get it. Read from the tree, so it follows the file watcher without touching the disk.
    public var hasAgentInstructions: Bool {
        root.item(at: Self.agentInstructionsPath)?.isAgentInstructions == true
    }
}
