import AgentKit
import Foundation
import SharedUI

/// Creates the settings model of the agent: the key lives in the Keychain, everything else in the defaults.
@MainActor
enum AgentSetup {
    static func makeSettings() -> AgentSettingsModel {
        #if DEBUG
        // A run on a copy of a vault (screenshots, automation) must not touch the Keychain or the settings of the
        // user: the key and the choices live in memory. `-N62AgentDemo YES` puts a made-up key there, so the panel
        // is ready (and a scripted provider answers, see `AgentDemo`); without it the panel has no key.
        if UserDefaults.standard.string(forKey: "N62OpenVault") != nil {
            let account = ClaudeConfiguration().apiKeyAccount
            let secrets = InMemorySecretStore(AgentDemo.isOn ? [account: "demo-not-a-real-key"] : [:])
            return AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: secrets)
        }
        #endif
        return AgentSettingsModel(store: UserDefaultsAgentSettingsStore(), secrets: KeychainSecretStore())
    }
}

#if DEBUG
/// Debug builds only, for screenshots: `-N62AgentDemo YES` (with `-N62OpenVault`) replaces the Claude API with a
/// script, so no key is needed and nothing leaves the Mac; `-N62AgentAsk <text>` sends that message once the
/// panel is ready. The answers are made up for the sample vault (`Fixtures/SampleVault`).
@MainActor
enum AgentDemo {
    static var isOn: Bool { UserDefaults.standard.bool(forKey: "N62AgentDemo") }

    static func makeFactory() -> AgentPanelModel.ProviderFactory {
        let provider = ScriptedAgentProvider(script, delay: .milliseconds(120))
        return { _, _ in provider }
    }

    /// Sends the message of `-N62AgentAsk` (the panel has to be ready first: the index of the vault is built).
    static func ask(_ panel: AgentPanelModel) async {
        guard let text = UserDefaults.standard.string(forKey: "N62AgentAsk") else { return }
        for _ in 0..<200 where panel.availability != .ready { try? await Task.sleep(for: .milliseconds(100)) }
        panel.draft = text
        panel.send()
    }

    private static var czech: Bool { Locale.current.language.languageCode?.identifier == "cs" }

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
