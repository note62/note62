import Foundation
import Testing

@testable import SharedUI

@Suite struct ActiveVaultPolicyTests {
    let vaultA = UUID()
    let vaultB = UUID()

    @Test func returningToTheFirstWindowMakesItsVaultActiveAgain() {
        // Windows A and B are open, B was opened last (active); the user comes back to A.
        let action = ActiveVaultPolicy.action(for: .windowBecameKey, window: vaultA, active: vaultB)
        #expect(action == .adopt)
    }

    @Test func aWindowWithoutAVaultDoesNotTakeTheActiveVault() {
        #expect(ActiveVaultPolicy.action(for: .windowBecameKey, window: nil, active: vaultB) == .keep)
    }

    @Test func openingAVaultInAWindowMakesItActive() {
        let action = ActiveVaultPolicy.action(for: .vaultChanged(previous: nil), window: vaultA, active: vaultB)
        #expect(action == .adopt)
    }

    @Test func closingTheActiveVaultReleasesIt() {
        let action = ActiveVaultPolicy.action(for: .vaultChanged(previous: vaultA), window: nil, active: vaultA)
        #expect(action == .release)
    }

    @Test func closingAVaultThatIsNotActiveLeavesTheActiveOne() {
        let action = ActiveVaultPolicy.action(for: .vaultChanged(previous: vaultA), window: nil, active: vaultB)
        #expect(action == .keep)
    }
}
