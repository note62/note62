import VaultKit

extension VaultSession {
    /// The rules of the vault for agents: `AGENTS.md` in its root (#683).
    public static let agentInstructionsPath = AgentInstructionChain.fileName

    /// Whether the root of the vault holds `AGENTS.md` as a plain note. A locked one (`AGENTS.md.n62lock`) is not the
    /// rules: agents never get it. Read from the tree, so it follows the file watcher without touching the disk.
    public var hasAgentInstructions: Bool {
        root.item(at: Self.agentInstructionsPath)?.isAgentInstructions == true
    }

    /// Opens a file the app has just written (`AGENTS.md` from the settings): the tree takes the change first, so the
    /// open does not wait for the file watcher (#752).
    public func openWritten(_ path: String) async {
        await handle([.changed(path)])
        open(path)
    }
}
