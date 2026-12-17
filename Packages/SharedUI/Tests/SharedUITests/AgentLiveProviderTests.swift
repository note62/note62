import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

@Suite struct AgentLiveProviderTests {
    @Test func theWrapperPassesOnWhetherTheChosenProviderTakesImagesAndPDF() {
        let selection = ProviderSelection(choice: .anthropic, model: "m")
        let box = SelectionBox(selection)
        let secrets = InMemorySecretStore([:])
        let claude = LiveProvider(
            box: box, secrets: secrets,
            make: { selection, secrets in
                ClaudeProvider(
                    configuration: ClaudeConfiguration(model: selection.model ?? ClaudeConfiguration.defaultModel),
                    secrets: secrets)
            })
        #expect(claude.acceptsBinaryAttachments)
        let none = LiveProvider(box: box, secrets: secrets, make: { _, _ in nil })
        #expect(!none.acceptsBinaryAttachments)
    }
}
