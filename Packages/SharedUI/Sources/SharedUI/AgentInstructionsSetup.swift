import AgentKit
import Foundation
import VaultKit

/// The rules of a vault for agents (`AGENTS.md`), as the settings of the Mac and of iOS set them up: the two apps
/// differ only in how they ask (docs/08, "Pravidla vaultu pro agenty").
extension Vault {
    /// True when the vault has an `AGENTS.md` (a locked one too).
    public var hasAgentInstructionsFile: Bool {
        [AgentInstructionsFile.agentsName, AgentInstructionsFile.agentsName + ".n62lock"].contains { name in
            (try? url(for: name)).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        }
    }

    /// Writes the part of `AGENTS.md` the wizard owns, in the language of the app (`code`), with the folders of the
    /// vault. Text of the owner outside that part is never replaced (see `AgentWizard.write`).
    public func writeAgentInstructions(
        _ answers: AgentWizardAnswers, languageCode code: String?, allowAppend: Bool
    ) throws -> AgentWizard.Outcome {
        try AgentWizard.write(
            in: self, answers: answers, language: AgentWizardLanguage(code: code),
            folders: AgentInstructionsFile.Folders(vault: self), structure: AgentVaultStructure.Layout(vault: self),
            allowAppend: allowAppend)
    }
}
