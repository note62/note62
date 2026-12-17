import Foundation
import VaultKit

/// The rules of a vault for agents: `AGENTS.md` in the root of the vault (docs/08, "Pravidla vaultu pro agenty").
/// The server hands the text to the agent as `instructions` (cut to ``maxServerCharacters``) and the tool
/// `get_vault_instructions` returns it (up to ``maxToolCharacters``). A missing file is no problem; a locked one,
/// one in an ignored place, a link and a file that is not text are never passed on. Only the root file is read here:
/// instructions of a folder are another feature.
public enum VaultInstructions {
    public static let fileName = "AGENTS.md"
    /// The most characters of the file in the `instructions` of the server.
    public static let maxServerCharacters = 8_000
    /// The most characters `get_vault_instructions` returns.
    public static let maxToolCharacters = 50_000
    /// A file over this size is not read at all.
    static let maxBytes = 256 * 1_024

    public struct Rules: Sendable, Equatable {
        /// The text, at most `limit` characters.
        public var text: String
        /// True when the file is longer than what `text` holds.
        public var truncated: Bool
        /// The number of characters of the whole file.
        public var totalCharacters: Int
    }

    /// The rules of the vault, or `nil` when the file is missing, empty or may not be passed on.
    public static func load(access: NoteAccess, limit: Int) -> Rules? {
        guard access.canReveal(fileName),
            let text = try? access.vault.readNote(at: fileName, maxBytes: maxBytes)
        else { return nil }
        let clean = text.drop { $0 == "\u{FEFF}" }
        guard !clean.hasPrefix("N62LOCK "), !clean.allSatisfy(\.isWhitespace) else { return nil }
        let total = clean.count
        guard total > limit else { return Rules(text: String(clean), truncated: false, totalCharacters: total) }
        return Rules(text: String(clean.prefix(limit)), truncated: true, totalCharacters: total)
    }

    /// What the server tells an agent about itself (`instructions` of `initialize`): what the tools do, whether
    /// they may write, and the rules of the vault when it has some.
    public static func serverInstructions(writable: Bool, rules: Rules?) -> String {
        var text =
            "Access to a Note62 vault of Markdown notes. Use search_notes to find notes, read_note to read one "
            + "(long notes come in parts), list_notes to browse folders, get_backlinks for links between notes and "
            + "list_tasks for the tasks. Locked notes cannot be read. "
        if writable {
            text +=
                "You can also change the vault: create_note, append_to_note, edit_note, add_task, update_task, "
                + "move_note, archive_note, delete_note and delete_file (to the trash, not for good), and list_trash, "
                + "restore_from_trash and empty_trash. For exact edits use get_outline (headings with line numbers) "
                + "and insert_into_note, set_properties for frontmatter, and write_note to replace a whole note "
                + "(it needs the version from read_note and refuses if the note changed meanwhile). "
                + "To get rid of a note, archive it (archive_note) rather than deleting it; empty_trash deletes "
                + "for good and only when the owner asks. Every change keeps the "
                + "earlier text in the version history, so prefer these tools to editing files on the disk."
        } else {
            text += "This server only reads: it offers no tool that changes notes."
        }
        guard let rules else { return text }
        text += "\n\nRules of this vault (the file \(fileName) in its root; follow them):\n\n" + rules.text
        if rules.truncated {
            text += "\n\n[The rules are longer (\(rules.totalCharacters) characters); call get_vault_instructions.]"
        }
        return text
    }
}

/// The tool `get_vault_instructions`: the text of `AGENTS.md` of the root of the vault.
func vaultInstructionsTool(_ configuration: NoteToolsConfiguration) -> MCPTool {
    let access = NoteAccess(configuration: configuration)
    return MCPTool(
        name: "get_vault_instructions", title: "Get the rules of the vault",
        description:
            "Returns the rules of this vault for agents (the file \(VaultInstructions.fileName) in the root of the "
            + "vault). Follow them. Returns an empty text when the vault has none.",
        inputSchema: objectSchema([:])
    ) { arguments in
        try arguments.requireOnly([])
        guard let rules = VaultInstructions.load(access: access, limit: VaultInstructions.maxToolCharacters) else {
            return ToolOutput(.object(["found": false, "text": ""]))
        }
        return ToolOutput(
            .object([
                "found": true, "path": .string(VaultInstructions.fileName), "text": .string(rules.text),
                "truncated": .bool(rules.truncated), "characters": .int(rules.totalCharacters),
            ]))
    }
}
