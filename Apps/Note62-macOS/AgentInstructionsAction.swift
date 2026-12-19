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
    static func paletteCommand(_ session: VaultSession, appearance: AppearanceModel) -> PaletteCommand {
        PaletteCommand(id: "createAgentInstructions", title: String(localized: "Set Up Agent Instructions…")) {
            Task { await runWizard(vault: session.vault, session: session, appearance: appearance) }
        }
    }

    /// The optional last step of creating a new vault (#824): offers the wizard; "Skip" leaves the vault as it is (the
    /// agent panel then shows a closable strip with the same offer).
    static func offerForNewVault(_ session: VaultSession, appearance: AppearanceModel) async {
        guard !hasInstructions(session.vault) else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = String(localized: "Set up the assistant?")
        alert.informativeText = String(
            localized:
                """
                Answer a few questions and Note62 writes AGENTS.md for this vault: how the agent should address you, \
                in which language it replies and what it must not touch. You can skip it and do it later.
                """
        )
        alert.addButton(withTitle: String(localized: "Set Up Assistant"))
        alert.addButton(withTitle: String(localized: "Skip"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        await runWizard(vault: session.vault, session: session, appearance: appearance)
    }

    /// "Edit Agent Instructions" (Settings › Agent, #752): opens `AGENTS.md` of the vault in the editor, or starts the
    /// wizard when the vault has none. The file opens in the editing mode, not in the preview, and the Settings window
    /// that the button lives in (`settingsWindow`) closes, so that the note is in front (#848). The result is true when
    /// the existing file was opened.
    @discardableResult
    static func edit(
        vault: Vault, session: VaultSession?, appearance: AppearanceModel, settingsWindow: NSWindow? = nil
    ) async -> Bool {
        var opened = false
        switch AgentInstructionsFile.editAction(in: vault) {
        case .open(let path):
            // The mode is kept by the window; the request covers a note that is not open yet, the stored mode one that
            // already is.
            UserDefaults.standard.set(ViewMode.editor.rawValue, forKey: ViewMode.storageKey)
            session?.openForEditing(path)
            opened = session != nil
            if opened { settingsWindow?.close() }
        case .create:
            await runWizard(vault: vault, session: session, appearance: appearance)
        }
        NSApp.activate(ignoringOtherApps: true)
        return opened
    }

    /// The wizard: asks, writes the block of `AGENTS.md` and shows the file. A file without the block of the wizard
    /// gets it at its end only after a confirmation.
    static func runWizard(vault: Vault, session: VaultSession?, appearance: AppearanceModel) async {
        NSApp.activate(ignoringOtherApps: true)
        let current = AgentWizard.currentAnswers(in: vault)
        let folders = session?.allFolders.filter { !$0.hasPrefix(".") } ?? []
        guard
            let answers = await AgentWizardPanel.ask(
                vault: vault, initial: current.answers ?? AgentWizardAnswers(), folders: folders,
                updatesExisting: current.hasFile, appearance: appearance)
        else { return }
        let language = AgentWizardLanguage(code: Bundle.main.preferredLocalizations.first)
        let layout = AgentInstructionsFile.Folders(vault: vault)
        let structure = AgentVaultStructure.Layout(vault: vault)
        do {
            var outcome = try AgentWizard.write(
                in: vault, answers: answers, language: language, folders: layout, structure: structure, allowAppend: false)
            if outcome == .needsConfirmation {
                guard confirmAppend() else { return }
                outcome = try AgentWizard.write(
                    in: vault, answers: answers, language: language, folders: layout, structure: structure, allowAppend: true)
            }
            switch outcome {
            case .untouched:
                inform(
                    String(localized: "Agent instructions were not changed"),
                    String(
                        localized:
                            """
                            The file AGENTS.md is locked, changed meanwhile or the markers of the wizard in it are damaged. \
                            It was left as it is.
                            """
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

/// The window of the wizard (#848). It is an ordinary window that is not run modally: `ask` returns when the person
/// finishes, with the answers or `nil` when they cancel or close it. A nested modal loop started from the action of a
/// SwiftUI button left the controls of the new window dead (only the AppKit text field worked), so nothing here runs
/// one; the callers wait for the result with `await`.
@MainActor
final class AgentWizardPanel: NSObject, NSWindowDelegate {
    /// The windows that are open, by the root of the vault they were opened for. A second request for the same vault
    /// brings its window to the front; a request for another vault opens a window of its own, so the answers always
    /// go to the vault the wizard was invoked for (#853).
    private static var open: [String: AgentWizardPanel] = [:]

    /// The key of the window in `open`; set while the window is registered.
    private var vaultKey: String?

    private let panel = NSPanel(
        contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private var continuation: CheckedContinuation<AgentWizardAnswers?, Never>?

    static func ask(
        vault: Vault, initial: AgentWizardAnswers, folders: [String], updatesExisting: Bool,
        appearance: AppearanceModel
    ) async -> AgentWizardAnswers? {
        let key = vault.rootURL.standardizedFileURL.path
        if let existing = open[key] {
            existing.panel.makeKeyAndOrderFront(nil)
            return nil
        }
        let owner = AgentWizardPanel()
        owner.vaultKey = key
        open[key] = owner
        return await withCheckedContinuation { continuation in
            owner.continuation = continuation
            owner.show(
                vaultName: vault.rootURL.lastPathComponent, initial: initial, folders: folders,
                updatesExisting: updatesExisting, appearance: appearance)
        }
    }

    private func show(
        vaultName: String, initial: AgentWizardAnswers, folders: [String], updatesExisting: Bool,
        appearance: AppearanceModel
    ) {
        // The vault in the title tells the windows of several vaults apart.
        panel.title = String(localized: "Agent Instructions") + " – " + vaultName
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        // The window follows the look chosen in the app, not only the one of the system; the content takes its
        // colors from the theme (`AgentWizardHost`).
        switch appearance.preferredColorScheme {
        case .dark?: panel.appearance = NSAppearance(named: .darkAqua)
        case .light?: panel.appearance = NSAppearance(named: .aqua)
        default: panel.appearance = nil
        }
        let view = AgentWizardHost(
            appearance: appearance, answers: initial, folders: folders, updatesExisting: updatesExisting
        ) { [weak self] answers in
            self?.finish(answers)
        }
        panel.contentViewController = NSHostingController(rootView: view)
        panel.center()
        panel.makeKeyAndOrderFront(nil)
    }

    private func finish(_ answers: AgentWizardAnswers?) {
        guard let continuation else { return }
        self.continuation = nil
        if let vaultKey, Self.open[vaultKey] === self { Self.open[vaultKey] = nil }
        panel.delegate = nil
        panel.close()
        continuation.resume(returning: answers)
    }

    /// The close button of the title bar cancels, like "Cancel".
    func windowWillClose(_ notification: Notification) { finish(nil) }
}
