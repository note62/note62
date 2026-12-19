import SwiftUI
import VaultKit

/// "Vault Rules" in Settings › Agent: creates `AGENTS.md` with the conventions of Note62 (docs/08, "Pravidla vaultu
/// pro agenty"). The file is an ordinary note of the vault: the person edits it there.
struct AgentVaultRulesSection: View {
    let vault: Vault
    @Environment(ActiveSync.self) private var activeSync
    @State private var exists = false

    var body: some View {
        Section {
            LabeledContent("Agent instructions") {
                HStack {
                    Button("Set Up Agent Instructions…") {
                        AgentInstructionsAction.runWizard(vault: vault, session: activeSync.session)
                        exists = AgentInstructionsAction.hasInstructions(vault)
                    }
                    Button("Edit Agent Instructions") {
                        AgentInstructionsAction.edit(vault: vault, session: activeSync.session)
                        exists = AgentInstructionsAction.hasInstructions(vault)
                    }
                }
            }
        } header: {
            Text("Vault Rules")
        } footer: {
            if exists {
                Text("The vault has the file AGENTS.md. Edit it like any note; agents get its text.")
            } else {
                Text(
                    """
                    Creates AGENTS.md in the vault with the conventions of Note62 (tasks, callouts, links, tags, folders). \
                    Agents follow it; an existing file is never replaced.
                    """)
            }
        }
        .task(id: vault.id) { exists = AgentInstructionsAction.hasInstructions(vault) }
    }
}
