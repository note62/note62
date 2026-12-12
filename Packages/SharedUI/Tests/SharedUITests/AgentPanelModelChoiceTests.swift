import AgentKit
import Foundation
import Observation
import Testing

@testable import SharedUI

/// The model and the effort chosen in the panel.
@MainActor
extension AgentPanelChoicesTests {
    @Test func theModelAndTheEffortAreOfferedOnlyForTheDirectAPI() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        // The panel starts with the ACP agent of the settings.
        #expect(!setup.panel.offersModelChoice)
        setup.panel.selectBackend(.api)
        #expect(setup.panel.offersModelChoice)
        setup.panel.selectBackend(.onDevice)
        #expect(!setup.panel.offersModelChoice)
    }

    @Test func choosingAModelChangesTheSettingsAndTheNextRequestButKeepsTheConversation() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        setup.panel.selectBackend(.api)
        setup.panel.append(.user(text: "Hello", note: nil, selectionCharacters: nil))
        let before = setup.panel.entries.count

        setup.panel.selectModel("claude-opus-5-5")
        #expect(setup.panel.selectedModel == "claude-opus-5-5")
        #expect(setup.settings.settings.model == "claude-opus-5-5")
        #expect(setup.panel.entries.count == before)
        #expect(setup.settings.selection(for: .anthropic, vault: nil).model == "claude-opus-5-5")
    }

    @Test func theEffortFollowsTheLevelsOfTheModel() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        setup.panel.selectBackend(.api)
        setup.panel.selectModel("claude-opus-5-5")
        setup.panel.selectEffort(.xhigh)
        #expect(setup.panel.selectedEffort == .xhigh)
        #expect(setup.settings.selection(for: .anthropic, vault: nil).effort == .xhigh)

        // The 4.6 models have no `xhigh`: the nearest level is taken.
        setup.panel.selectModel("claude-sonnet-4-6")
        #expect(setup.panel.effortLevels == [.low, .medium, .high, .max])
        #expect(setup.panel.selectedEffort == .high)

        // A model without the setting hides the row.
        setup.panel.selectModel("claude-haiku-4-5")
        #expect(setup.panel.selectedEffort == nil)
        #expect(setup.settings.selection(for: .anthropic, vault: nil).effort == nil)
    }

    @Test func theModelOfAnotherProviderIsKeptApart() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        setup.panel.selectBackend(.api)
        setup.panel.selectProvider(.openAI)
        setup.panel.selectModel("gpt-5")
        #expect(setup.settings.settings.providerModels["openai"] == "gpt-5")
        #expect(setup.settings.settings.model != "gpt-5")
        #expect(setup.panel.effortLevels == [.low, .medium, .high])
    }

    @Test func theControlsObserveTheSettingsOfTheVault() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        let vault = setup.session.vault.id
        setup.settings.setUsesOwnSettings(true, for: vault)
        setup.panel.selectBackend(.api)
        let changes = ChangeCounter()
        withObservationTracking {
            _ = setup.panel.selectedModel
            _ = setup.panel.selectedEffort
        } onChange: {
            changes.count += 1
        }
        setup.panel.selectModel("claude-opus-5-5")
        #expect(changes.count == 1)
    }
}

/// Counts what an observation reports (the closure of `withObservationTracking` is `@Sendable`).
private final class ChangeCounter: @unchecked Sendable {
    var count = 0
}
