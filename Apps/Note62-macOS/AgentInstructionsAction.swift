import AgentKit
import AppKit
import SharedUI
import VaultKit

/// "Create Agent Instructions" (Settings › Agent and the palette): writes `AGENTS.md` into the root of the vault from
/// the template with the conventions of Note62 and offers `CLAUDE.md` with the line `@AGENTS.md`. An existing file
/// is never replaced (docs/08, "Pravidla vaultu pro agenty").
@MainActor
enum AgentInstructionsAction {
    /// True when the vault has an `AGENTS.md` (a locked one too).
    static func hasInstructions(_ vault: Vault) -> Bool {
        [AgentInstructionsFile.agentsName, AgentInstructionsFile.agentsName + ".n62lock"].contains { name in
            (try? vault.url(for: name)).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        }
    }

    /// The command of the palette: the action, then `AGENTS.md` opens in the window.
    static func paletteCommand(_ session: VaultSession) -> PaletteCommand {
        PaletteCommand(id: "createAgentInstructions", title: String(localized: "Create Agent Instructions")) {
            run(vault: session.vault) { path in Task { await session.openWritten(path) } }
        }
    }

    /// "Edit Agent Instructions" (Settings › Agent, #752): opens `AGENTS.md` of the vault in the editor, or creates it
    /// first when the vault has none. Without a window (`session` is `nil`) it only creates the file.
    static func edit(vault: Vault, session: VaultSession?) {
        switch AgentInstructionsFile.editAction(in: vault) {
        case .open(let path):
            session?.open(path)
        case .create:
            run(vault: vault, open: session.map { session in { path in Task { await session.openWritten(path) } } })
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Runs the action. `open` shows `AGENTS.md` afterwards (the palette opens it in the window).
    static func run(vault: Vault, open: ((String) -> Void)? = nil) {
        do {
            let outcome = try AgentInstructionsFile.create(in: vault, folders: .init(vault: vault))
            if outcome == .alreadyExists {
                inform(
                    String(localized: "Agent instructions already exist"),
                    String(localized: "The file AGENTS.md is already in the vault. It was left as it is."))
            }
            if AgentInstructionsFile.claudeFileIsMissing(in: vault), offersClaudeFile() {
                try AgentInstructionsFile.createClaudeFile(in: vault)
            }
            if outcome == .created { open?(AgentInstructionsFile.agentsName) }
        } catch {
            inform(String(localized: "The agent instructions could not be created"), error.localizedDescription)
        }
    }

    private static func offersClaudeFile() -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "Create CLAUDE.md too?")
        alert.informativeText = String(
            localized:
                "Claude Code reads CLAUDE.md. The file will only hold the line @AGENTS.md, so Claude Code follows the same rules."
        )
        alert.addButton(withTitle: String(localized: "Create CLAUDE.md"))
        alert.addButton(withTitle: String(localized: "Not Now"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func inform(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: String(localized: "OK"))
        alert.runModal()
    }
}
