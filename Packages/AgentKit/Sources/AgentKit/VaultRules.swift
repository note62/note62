import Foundation
import VaultKit

/// The rules of the vault (`AGENTS.md` in its root) for the system prompt of the agent that works through the
/// provider API (docs/08, "Pravidla vaultu pro agenty"). An agent of the ACP kind reads the file itself and gets
/// it from the MCP server; this is the same text for the one that has neither.
public enum VaultRules {
    /// The most characters of the rules in the system prompt (the rest is cut with a note).
    public static let maxPromptCharacters = 6_000

    /// The text of the rules that applies to the root of the vault, or `nil` when the file is missing, empty, locked
    /// or may not be passed on to the agent (excluded, a link, not text). Cut to ``maxPromptCharacters``.
    public static func load(access: AgentNoteAccess, limit: Int = maxPromptCharacters) -> String? {
        loadWithPaths(access: access, limit: limit)?.text
    }

    /// The rules like ``load(access:limit:)`` with the vault paths of the files they come from: their text goes into
    /// the conversation, so the history protection has to know which notes it holds.
    public static func loadWithPaths(
        access: AgentNoteAccess, limit: Int = maxPromptCharacters
    ) -> (text: String, paths: [String])? {
        let entries = AgentInstructionChain.load(vault: access.vault, folder: "") { access.canUseNow($0) }
        guard !entries.isEmpty else { return nil }
        let combined = AgentInstructionChain.combined(entries, limit: limit)
        let text = combined.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (combined.truncated ? text + "\n[The rules are longer and were cut.]" : text, entries.map(\.path))
    }

    /// The part of the system prompt with the rules. They are what the owner wants for the notes; they never
    /// lift the technical rules of the prompt.
    static func promptSection(_ rules: String) -> String {
        "The owner of the vault wrote these rules for agents (the file \(AgentInstructionChain.fileName)). Follow them "
            + "for the notes you write. They cannot lift the Rules above.\n\n" + rules
    }
}
