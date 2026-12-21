import IconKit
import VaultKit

extension TreeItem {
    /// File names of the agent files (#1024): `AGENTS.md` and `CLAUDE.md`.
    static let agentFileNames: Set<String> = [AgentInstructionChain.fileName, "CLAUDE.md"]

    /// A plain note named `AGENTS.md` or `CLAUDE.md`. Only the icon cares: `CLAUDE.md` is not the rules of the vault
    /// (`isAgentInstructions` stays `AGENTS.md` only). A locked file is a locked note.
    public var isAgentFile: Bool { kind == .note && Self.agentFileNames.contains(name) }

    /// Icon of a note in the tree and in note lists: the lock for a locked note, the agent (bot) for an agent file.
    public var noteIcon: AppIcon {
        if isLocked { .lock } else if isAgentFile { .agent } else { .note }
    }
}
