import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// #824, part C: when the agent panel offers the wizard of `AGENTS.md`.
@Suite struct AgentWizardOfferTests {
    private func scratchDefaults() throws -> (UserDefaults, String) {
        let suite = "agent-wizard-offer-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (defaults, suite)
    }

    @Test func isShownOnlyWhileTheVaultHasNoRules() throws {
        let (defaults, suite) = try scratchDefaults()
        let offer = AgentWizardOffer(defaults: defaults)
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let id = UUID()
        #expect(offer.isShown(vaultID: id, hasRules: false))
        #expect(!offer.isShown(vaultID: id, hasRules: true))
    }

    @Test func closingIsRememberedForThatVaultOnly() throws {
        let (defaults, suite) = try scratchDefaults()
        let offer = AgentWizardOffer(defaults: defaults)
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let first = UUID()
        let second = UUID()
        offer.dismiss(vaultID: first)
        #expect(!offer.isShown(vaultID: first, hasRules: false))
        #expect(offer.isShown(vaultID: second, hasRules: false))
        // A new instance over the same store (the next launch) still knows.
        #expect(AgentWizardOffer(defaults: defaults).isDismissed(vaultID: first))
        #expect(!AgentWizardOffer(defaults: defaults).isDismissed(vaultID: second))
    }

    @Test func closingTwiceKeepsOneEntry() throws {
        let (defaults, suite) = try scratchDefaults()
        let offer = AgentWizardOffer(defaults: defaults)
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let id = UUID()
        offer.dismiss(vaultID: id)
        offer.dismiss(vaultID: id)
        #expect(defaults.stringArray(forKey: AgentWizardOffer.defaultsKey) == [id.uuidString])
    }

    @MainActor @Test func aLockedAgentsFileCountsAsRules() async throws {
        let folder = try TempFolder()
        try folder.write("Note.md", "x")
        let plain = try await makeLockSession(folder, services: lockServices())
        defer { plain.stop() }
        #expect(!plain.hasAnyAgentInstructions)
        let locked = try TempFolder()
        try locked.write("AGENTS.md.n62lock", "N62LOCK 1\nsecret")
        let session = try await makeLockSession(locked, services: lockServices())
        defer { session.stop() }
        #expect(session.hasAnyAgentInstructions && !session.hasAgentInstructions)
    }
}
