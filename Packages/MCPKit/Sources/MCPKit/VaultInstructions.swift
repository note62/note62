import Foundation
import VaultKit

/// The rules of a vault for agents: `AGENTS.md` in the root of the vault (docs/08, "Pravidla vaultu pro agenty").
/// The server hands the text to the agent as `instructions` (cut to ``maxServerCharacters``) and the tool
/// `get_vault_instructions` returns it (up to ``maxToolCharacters``). A missing file is no problem; a locked one,
/// one in an ignored place, a link and a file that is not text are never passed on. The server passes on the root file;
/// the tool also returns the files of the folders down to its `path` (``AgentInstructionChain``).
public enum VaultInstructions {
    public static let fileName = "AGENTS.md"
    /// The most characters of the file in the `instructions` of the server.
    public static let maxServerCharacters = 8_000
    /// The most characters `get_vault_instructions` returns.
    public static let maxToolCharacters = 50_000

    public struct Rules: Sendable, Equatable {
        /// The text, at most `limit` characters.
        public var text: String
        /// True when the file is longer than what `text` holds.
        public var truncated: Bool
        /// The number of characters of the whole file.
        public var totalCharacters: Int
        /// The paths of the files the text comes from, root first.
        public var paths: [String]
    }

    /// The files that apply to `folder`, root first (the nearer one wins), or `nil` when there is none that may be
    /// passed on. The text is cut to `limit` characters, the farthest files first.
    public static func load(access: NoteAccess, limit: Int, folder: String = "") -> Rules? {
        let entries = AgentInstructionChain.load(vault: access.vault, folder: folder, canReveal: access.canReveal)
        guard !entries.isEmpty else { return nil }
        let combined = AgentInstructionChain.combined(entries, limit: limit)
        return Rules(
            text: combined.text, truncated: combined.truncated, totalCharacters: combined.totalCharacters,
            paths: entries.map(\.path))
    }

    /// What the server tells an agent about itself (`instructions` of `initialize`): what the tools do, whether
    /// they may write, and the rules of the vault when it has some.
    public static func serverInstructions(writable: Bool, rules: Rules?) -> String {
        var text =
            "Access to a Note62 vault of Markdown notes. Use search_notes to find notes, read_note to read one "
            + "(long notes come in parts), list_notes to browse folders, get_backlinks for links between notes and "
            + "list_tasks for the tasks. Locked notes cannot be read. "
            + "For habits there are list_habits and get_habit. "
        if writable {
            text +=
                "You can also change the vault: create_note, append_to_note, edit_note, add_task, update_task, "
                + "move_note, archive_note, delete_note and delete_file (to the trash, not for good), and list_trash, "
                + "restore_from_trash and empty_trash. For exact edits use get_outline (headings with line numbers) "
                + "and insert_into_note, set_properties for frontmatter, and write_note to replace a whole note "
                + "(it needs the version from read_note and refuses if the note changed meanwhile). "
                + "Folders and files: create_folder, move_folder, delete_folder, move_file and write_attachment "
                + "(a small file as base64). "
                + "Earlier texts: list_versions, read_version and restore_version; get_daily_note (create: true makes "
                + "the note from the template of the daily notes); complete_task ticks a task. "
                + "log_habit checks a day of a habit and unlog_habit takes it back. "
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
            "Returns the rules of this vault for agents: the files \(VaultInstructions.fileName) from the root of the "
            + "vault down to the folder of 'path' (a note or a folder; without it the root only). A file in a "
            + "folder applies to the notes in it and the nearer file wins. Follow them. Returns an empty text "
            + "when the vault has none.",
        inputSchema: objectSchema([
            "path": [
                "type": "string",
                "description": "Vault-relative path of the note or folder you work on, e.g. 'Projects/Plan.md'.",
            ]
        ])
    ) { arguments in
        try arguments.requireOnly(["path"])
        var folder = ""
        if let path = try arguments.string("path"), !path.isEmpty {
            let root = access.vault.rootURL
            folder = AgentInstructionChain.folder(forPath: try access.folder(path)) { relative in
                var isDirectory: ObjCBool = false
                let exists = FileManager.default.fileExists(
                    atPath: root.appendingPathComponent(relative).path, isDirectory: &isDirectory)
                return exists && isDirectory.boolValue
            }
            guard !access.isHidden(folder, isDirectory: true) else { throw ToolError("Folder not found: \(path)") }
        }
        guard
            let rules = VaultInstructions.load(
                access: access, limit: VaultInstructions.maxToolCharacters, folder: folder)
        else { return ToolOutput(.object(["found": false, "text": ""])) }
        return ToolOutput(
            .object([
                "found": true, "path": .string(rules.paths.last ?? VaultInstructions.fileName),
                "files": .array(rules.paths.map { .string($0) }), "text": .string(rules.text),
                "truncated": .bool(rules.truncated), "characters": .int(rules.totalCharacters),
            ]))
    }
}
