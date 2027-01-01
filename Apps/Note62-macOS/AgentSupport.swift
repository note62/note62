import AgentKit
import Foundation
import SharedUI
import VaultKit

/// Creates the settings model of the agent: the key lives in the Keychain, everything else in the defaults.
@MainActor
enum AgentSetup {
    /// One for all windows and for the start at login.
    static let settings = makeSettings()

    private static func makeSettings() -> AgentSettingsModel {
        #if DEBUG
        // A run on a copy of a vault (screenshots, automation) must not touch the Keychain or the settings of the
        // user: the key and the choices live in memory. `-N62AgentDemo YES` puts a made-up key there, so the panel
        // is ready (and a scripted provider answers, see `AgentDemo`); without it the panel has no key.
        if UserDefaults.standard.string(forKey: "N62OpenVault") != nil {
            let account = ClaudeConfiguration().apiKeyAccount
            let secrets = InMemorySecretStore(AgentDemo.isOn ? [account: "demo-not-a-real-key"] : [:])
            let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: secrets)
            // `-N62AgentACP <preset id>` (claude-code, codex, …) starts the panel with that real agent program
            // (it must be installed; a Direct build runs it). Max a few short questions: it uses the quota of the person.
            let real = UserDefaults.standard.string(forKey: "N62AgentACP")
            if let command = ACPAgentCommand.presets.first(where: { $0.id == real }) {
                settings.addACPAgent(preset: command)
                // The only agent the panel offers, so it starts with it (there is no default agent).
                settings.setAgent(AgentChoiceKey.api(.anthropic), enabled: false)
            } else if AgentDemo.acpMode != nil {
                // The panel starts with an ACP agent (played by a script, see `AgentDemo.makeACP`).
                settings.addACPAgent(preset: ACPAgentCommand.presets[0])
                settings.setAgent(AgentChoiceKey.api(.anthropic), enabled: false)
            }
            return settings
        }
        #endif
        let settings = AgentSettingsModel(store: UserDefaultsAgentSettingsStore(), secrets: KeychainSecretStore())
        settings.remoteSecurity = RemoteAgentSecurity.live
        // The settings used to be shared by all vaults: each vault known now gets a copy (docs/09), later ones start empty.
        settings.migrateLegacySettings(vaults: UserDefaultsVaultStore().recents.map(\.id))
        // Copies of tokens that an earlier run did not finish.
        settings.resumeTokenCopies()
        return settings
    }
}

#if DEBUG
/// Debug builds only, for screenshots: `-N62AgentDemo YES` (with `-N62OpenVault`) replaces the Claude API with a
/// script, so no key is needed and nothing leaves the Mac; `-N62AgentAsk <text>` sends that message once the
/// panel is ready. The answers are made up for the sample vault (`Fixtures/SampleVault`).
@MainActor
enum AgentDemo {
    static var isOn: Bool { UserDefaults.standard.bool(forKey: "N62AgentDemo") }

    /// The history folder of the demos: a folder of the temporary files, so the demo never reads or writes the real one.
    /// `-N62AgentHistoryDir <path>` chooses it; `nil` outside the demos.
    static var historyDirectory: URL? {
        guard isOn || acpMode != nil || UserDefaults.standard.string(forKey: "N62AgentHistoryDir") != nil else {
            return nil
        }
        if let path = UserDefaults.standard.string(forKey: "N62AgentHistoryDir") { return URL(fileURLWithPath: path) }
        return FileManager.default.temporaryDirectory.appendingPathComponent("note62-demo-history.noindex")
    }

    /// `-N62AgentDemoACP permission|write|changes` starts the panel with an ACP agent played by a script: it asks
    /// for permission, proposes a write, or changes a file with its own tools.
    static var acpMode: String? { UserDefaults.standard.string(forKey: "N62AgentDemoACP") }

    /// The scripted ACP agent for `-N62AgentDemoACP`; the panel starts it instead of a process.
    static func makeACP(vault: Vault) -> ScriptedACPAgent? {
        guard let mode = acpMode else { return nil }
        if mode == "steps" { return ScriptedACPAgent([stepsScript]) }
        let path = "Projects/Zahrada/Plan.md"
        let old = "- [ ] Prořezat jabloň @2027-02-20 !"
        let text = (try? vault.readNote(at: path)) ?? ""
        var steps: [ScriptedACPAgent.Step] = [
            .plan(
                [
                    .init(czech ? "Přečíst plán zahrady" : "Read the garden plan", "completed"),
                    .init(czech ? "Najít úkoly bez štítku" : "Find tasks without a tag", "in_progress"),
                    .init(czech ? "Navrhnout úpravu" : "Suggest a change", "pending"),
                ]),
            .pause(.milliseconds(300)),
            .toolCall(
                id: "read-1", title: (czech ? "Čtu " : "Reading ") + path, kind: "read", status: "in_progress"),
            .pause(.milliseconds(300)),
            .toolUpdate(id: "read-1", status: "completed", text: czech ? "13 řádků" : "13 lines"),
            .text(
                czech
                    ? "V plánu je jeden úkol bez štítku. Navrhuju ho doplnit o #zahrada, ať ho najde pohled projektu."
                    : "One task in the plan has no tag. I suggest adding #zahrada so the project view finds it."),
        ]
        steps.append(.pause(.milliseconds(400)))
        switch mode {
        case "write":
            steps.append(.write(path: path, content: text.replacingOccurrences(of: old, with: old + " #zahrada")))
        case "changes":
            steps.append(
                .toolCall(
                    id: "edit-1", title: (czech ? "Upravuji " : "Editing ") + "Projects/Zahrada/Poznamky.md",
                    kind: "edit", status: "in_progress"))
            steps.append(.hang)
        default:
            steps.append(
                .permission(
                    title: (czech ? "Zapsat do " : "Write to ") + path,
                    options: [
                        .init("allow", czech ? "Povolit jednou" : "Allow once", "allow_once"),
                        .init("always", czech ? "Povolit vždy" : "Always allow", "allow_always"),
                        .init("deny", czech ? "Zamítnout" : "Reject", "reject_once"),
                    ]))
        }
        return ScriptedACPAgent([steps])
    }

    /// `-N62AgentDemoACP steps`: shell reads, a search, a listing, a read outside the vault, a failed command and a
    /// read that is still running (`-N62AgentStepsOpen YES` opens the details of the lines).
    private static var stepsScript: [ScriptedACPAgent.Step] {
        func shell(_ id: String, _ command: String, _ status: String = "completed") -> ScriptedACPAgent.Step {
            .toolCall(id: id, title: command, kind: "execute", status: status, rawInput: ["command": .string(command)])
        }
        let output = czech ? "# Plán zahrady\n\n- [ ] Prořezat jabloň" : "# Garden plan\n\n- [ ] Prune the apple tree"
        return [
            .text(czech ? "Podívám se na poznámky o zahradě." : "I will look at the notes about the garden."),
            shell("s1", #"cat "Projects/Zahrada/Plan.md""#),
            .toolUpdate(id: "s1", status: "completed", text: output),
            shell("s2", "head -n 30 Projects/Zahrada/Poznamky.md"),
            .toolCall(
                id: "s3", title: "Read", kind: "read", status: "completed",
                rawInput: ["file_path": "Journal/2026-12-12.md"]),
            shell("s4", "sed -n '1,40p' Inbox.md"),
            shell("s5", #"rg -n "jabloň" ."#),
            shell("s6", "ls Projects"),
            shell("s7", "cat /etc/hosts"),
            shell("s8", "git status", "failed"),
            .pause(.milliseconds(400)),
            shell("s9", "cat Projects/Zahrada/Plan.md", "in_progress"),
            .hang,
        ]
    }

    /// With `changes`, the "agent" writes a file by itself while its turn runs (outside ACP).
    static func writeOwnFile(vault: Vault) async {
        guard acpMode == "changes" else { return }
        try? await Task.sleep(for: .seconds(2))
        let url = vault.rootURL.appendingPathComponent("Projects/Zahrada/Poznamky.md")
        try? "# Poznámky\n\nZapsáno agentem vlastním nástrojem.\n".write(to: url, atomically: true, encoding: .utf8)
    }

    static func makeFactory() -> AgentPanelModel.ProviderFactory {
        let provider = ScriptedAgentProvider(script, delay: .milliseconds(120))
        return { _, _ in provider }
    }

    /// Sends the message of `-N62AgentAsk` (the panel has to be ready first: the index of the vault is built).
    static func ask(_ panel: AgentPanelModel, vault: Vault) async {
        guard let text = UserDefaults.standard.string(forKey: "N62AgentAsk") else { return }
        // The demo asks at once: the agent the panel shows is started first (#902).
        if !panel.isAgentRunning, case .start(let choice) = panel.startOffer(isFound: { _ in true }) {
            panel.startConversation(with: choice)
        }
        for _ in 0..<200 where panel.availability != .ready { try? await Task.sleep(for: .milliseconds(100)) }
        panel.draft = text
        panel.send()
        await writeOwnFile(vault: vault)
    }

    static var czech: Bool { Locale.current.language.languageCode?.identifier == "cs" }

    private static var script: [[ScriptedAgentProvider.Step]] {
        let path = "Projects/Zahrada/Plan.md"
        let old = "- [ ] Prořezat jabloň @2027-02-20 !"
        return [
            [.tool(name: "read_note", input: .object(["path": .string(path)]))],
            [
                .text(
                    czech
                        ? "V plánu je jeden úkol bez štítku. Navrhuju ho doplnit o #zahrada, ať ho najde pohled projektu."
                        : "One task in the plan has no tag. I suggest adding #zahrada so the project view finds it."),
                .tool(
                    name: "propose_edit",
                    input: .object([
                        "path": .string(path), "old_text": .string(old), "new_text": .string(old + " #zahrada"),
                        "summary": .string(czech ? "Doplní štítek #zahrada." : "Adds the #zahrada tag."),
                    ])),
            ],
            [
                .text(
                    czech
                        ? "Změna je jen na jednom řádku, stačí ji schválit."
                        : "Only one line changes. Approve it to apply it.")
            ],
        ]
    }
}
#endif
