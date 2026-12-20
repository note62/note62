import Testing

@testable import TasksKit

@Suite struct DockBadgePolicyTests {
    private func actions(_ count: Int, _ authorization: BadgeAuthorization, asked: Bool = false) -> [DockBadgeAction] {
        DockBadgePolicy.actions(count: count, authorization: authorization, alreadyAsked: asked)
    }

    @Test func theSwitchOffClearsAndNeverAsks() {
        for authorization in [BadgeAuthorization.notRequested, .allowed, .denied] {
            for asked in [false, true] {
                #expect(
                    DockBadgePolicy.actions(
                        count: 5, authorization: authorization, alreadyAsked: asked, enabled: false) == [.clear])
            }
        }
    }

    @Test func dockOffMenuBarOnAsksOnceAndKeepsTheDockBadgeEmpty() {
        func actions(_ count: Int, _ authorization: BadgeAuthorization, asked: Bool) -> [DockBadgeAction] {
            DockBadgePolicy.actions(
                count: count, authorization: authorization, alreadyAsked: asked, enabled: false,
                menuBarWantsPermission: true)
        }
        // Not asked yet, a number to show: ask (the menu bar badge needs the permission).
        #expect(actions(3, .notRequested, asked: false) == [.requestAuthorization])
        // After the approval the Dock badge stays cleared (the menu bar badge shows, see `TaskBadgeSettingsTests`).
        #expect(actions(3, .allowed, asked: true) == [.clear])
        // Never twice, never for nothing to show, never after a refusal.
        #expect(actions(3, .notRequested, asked: true) == [.clear])
        #expect(actions(0, .notRequested, asked: false) == [.clear])
        #expect(actions(3, .denied, asked: true) == [.clear])
        // Without the menu bar badge the Dock switch alone decides: no request.
        #expect(
            DockBadgePolicy.actions(
                count: 3, authorization: .notRequested, alreadyAsked: false, enabled: false,
                menuBarWantsPermission: false) == [.clear])
    }

    @Test func theSwitchOnBehavesAsBefore() {
        #expect(
            DockBadgePolicy.actions(count: 5, authorization: .allowed, alreadyAsked: true, enabled: true)
                == [.set(5)])
    }

    @Test func zeroClearsAndNeverAsks() {
        #expect(actions(0, .notRequested) == [.clear])
        #expect(actions(0, .allowed) == [.clear])
        #expect(actions(0, .denied) == [.clear])
    }

    @Test func firstNonZeroCountAsksForThePermission() {
        #expect(actions(3, .notRequested) == [.requestAuthorization])
    }

    @Test func itDoesNotAskTwice() {
        #expect(actions(3, .notRequested, asked: true) == [])
    }

    @Test func allowedShowsTheCount() {
        #expect(actions(7, .allowed) == [.set(7)])
        #expect(actions(7, .allowed, asked: true) == [.set(7)])
    }

    @Test func deniedIsRespected() {
        #expect(actions(7, .denied) == [])
        #expect(actions(7, .denied, asked: true) == [])
    }
}
