import Foundation
import Testing

@testable import SharedUI

@Suite struct ActiveVaultPolicyTests {
    private final class Token {}
    // Kept alive: the identifier of a released object may be reused.
    private let tokens = [Token(), Token(), Token()]
    var first: ObjectIdentifier { ObjectIdentifier(tokens[0]) }
    var second: ObjectIdentifier { ObjectIdentifier(tokens[1]) }

    @Test func returningToTheFirstWindowMakesItsSessionActiveAgain() {
        let action = ActiveVaultPolicy.action(for: .windowBecameKey, window: first, active: second, isKey: true)
        #expect(action == .adopt)
    }

    @Test func aWindowWithoutASessionDoesNotTakeTheActiveOne() {
        #expect(ActiveVaultPolicy.action(for: .windowBecameKey, window: nil, active: second, isKey: true) == .keep)
    }

    @Test func aVaultOpeningInTheKeyWindowBecomesActive() {
        let action = ActiveVaultPolicy.action(
            for: .sessionChanged(previous: nil), window: first, active: second, isKey: true)
        #expect(action == .adopt)
    }

    @Test func aVaultOpeningInABackgroundWindowDoesNotTakeOver() {
        let action = ActiveVaultPolicy.action(
            for: .sessionChanged(previous: nil), window: first, active: second, isKey: false)
        #expect(action == .keep)
    }

    @Test func aVaultOpeningInABackgroundWindowIsActiveWhenNothingIs() {
        let action = ActiveVaultPolicy.action(
            for: .sessionChanged(previous: nil), window: first, active: nil, isKey: false)
        #expect(action == .adopt)
    }

    @Test func theActiveWindowSwitchingVaultKeepsTheRole() {
        let action = ActiveVaultPolicy.action(
            for: .sessionChanged(previous: second), window: first, active: second, isKey: false)
        #expect(action == .adopt)
    }

    @Test func closingTheActiveSessionReleasesIt() {
        let action = ActiveVaultPolicy.action(
            for: .sessionChanged(previous: first), window: nil, active: first, isKey: true)
        #expect(action == .release)
    }

    @Test func aWindowCannotReleaseTheSessionOfAnotherWindow() {
        let action = ActiveVaultPolicy.action(
            for: .sessionChanged(previous: first), window: nil, active: second, isKey: true)
        #expect(action == .keep)
    }
}
