import AgentKit
import AppKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// The wizard of agent instructions (Settings › Agent and the palette, #824): asks a few questions and writes the
/// part of `AGENTS.md` that the wizard owns (with the conventions of Note62 into a new file), and offers `CLAUDE.md`
/// with the line `@AGENTS.md`. Foreign content of an existing file is never replaced (docs/08, "Pravidla vaultu pro
/// agenty").
@MainActor
enum AgentInstructionsAction {
    /// True when the vault has an `AGENTS.md` (a locked one too).
    static func hasInstructions(_ vault: Vault) -> Bool {
        [AgentInstructionsFile.agentsName, AgentInstructionsFile.agentsName + ".n62lock"].contains { name in
            (try? vault.url(for: name)).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        }
    }

    /// The command of the palette: the wizard, then `AGENTS.md` opens in the window.
    static func paletteCommand(_ session: VaultSession) -> PaletteCommand {
        PaletteCommand(id: "createAgentInstructions", title: String(localized: "Set Up Agent Instructions…")) {
            runWizard(vault: session.vault, session: session)
        }
    }

    /// "Edit Agent Instructions" (Settings › Agent, #752): opens `AGENTS.md` of the vault in the editor, or starts the
    /// wizard when the vault has none.
    static func edit(vault: Vault, session: VaultSession?) {
        switch AgentInstructionsFile.editAction(in: vault) {
        case .open(let path):
            session?.open(path)
        case .create:
            runWizard(vault: vault, session: session)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The wizard: asks, writes the block of `AGENTS.md` and shows the file. A file without the block of the wizard
    /// gets it at its end only after a confirmation.
    static func runWizard(vault: Vault, session: VaultSession?) {
        NSApp.activate(ignoringOtherApps: true)
        let current = AgentWizard.currentAnswers(in: vault)
        let folders = session?.allFolders.filter { !$0.hasPrefix(".") } ?? []
        guard
            let answers = AgentWizardPanel.ask(
                initial: current.answers ?? AgentWizardAnswers(), folders: folders, updatesExisting: current.hasFile)
        else { return }
        let language = AgentWizardLanguage(code: Bundle.main.preferredLocalizations.first)
        let layout = AgentInstructionsFile.Folders(vault: vault)
        do {
            var outcome = try AgentWizard.write(
                in: vault, answers: answers, language: language, folders: layout, allowAppend: false)
            if outcome == .needsConfirmation {
                guard confirmAppend() else { return }
                outcome = try AgentWizard.write(
                    in: vault, answers: answers, language: language, folders: layout, allowAppend: true)
            }
            switch outcome {
            case .untouched:
                inform(
                    String(localized: "Agent instructions were not changed"),
                    String(
                        localized:
                            "The file AGENTS.md is locked, changed meanwhile or the markers of the wizard in it are damaged. It was left as it is."
                    ))
            case .created, .updated:
                if AgentInstructionsFile.claudeFileIsMissing(in: vault), offersClaudeFile() {
                    try AgentInstructionsFile.createClaudeFile(in: vault)
                }
                if let session { Task { await session.openWritten(AgentInstructionsFile.agentsName) } }
            case .needsConfirmation:
                break
            }
        } catch {
            inform(String(localized: "The agent instructions could not be created"), error.localizedDescription)
        }
    }

    private static func confirmAppend() -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "Add the part of the wizard to AGENTS.md?")
        alert.informativeText = String(
            localized:
                "The file AGENTS.md has text of its own. The part made by the wizard will be added at its end; the rest stays as it is."
        )
        alert.addButton(withTitle: String(localized: "Add"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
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

/// The window of the wizard, run modally; the result is the answers or `nil` when the person cancels.
@MainActor
enum AgentWizardPanel {
    static func ask(initial: AgentWizardAnswers, folders: [String], updatesExisting: Bool) -> AgentWizardAnswers? {
        var result: AgentWizardAnswers?
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = String(localized: "Agent Instructions")
        let view = AgentWizardView(answers: initial, folders: folders, updatesExisting: updatesExisting) { answers in
            result = answers
            NSApp.stopModal()
        }
        .environment(\.chrome, ChromePalette.fallback)
        panel.contentViewController = NSHostingController(rootView: view)
        panel.center()
        NSApp.runModal(for: panel)
        panel.close()
        return result
    }
}
